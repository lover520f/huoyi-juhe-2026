'use strict';

// Executes the production QuickJS JNI bridge (native/quickjs/quickjs_jni.c)
// on a Linux JDK against a Java harness declared in the app's real package
// (com.fanren.yingshi.QuickJSBridge). The bridge binds by static JNI symbol
// name and by FindClass string, both of which carry the package name; this
// test is the regression lock that fails if either drifts from the Kotlin
// bridge class again (the failure mode is an UnsatisfiedLinkError on the
// first eval and a status probe that still reports the engine available).
// It also compiles the SpeechTempo JNI bridge and asserts its exported
// symbols carry the same package, since both bridges were renamed together.
const assert = require('node:assert/strict');
const { existsSync, mkdirSync, readFileSync, realpathSync } = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { before, test } = require('node:test');

const root = path.resolve(__dirname, '..');
const output = path.join(root, 'build', 'native-tests', 'quickjs-jni');
const quickjsLibrary = path.join(output, 'libhuoyi_quickjs.so');
const tempoLibrary = path.join(output, 'libshortplay_tempo.so');
const classes = path.join(output, 'classes');
const supported = process.platform === 'linux';
const required = process.env.NATIVE_JNI_REQUIRED === '1';
const skip = !supported && !required ? 'Real JNI regression requires Linux and a JDK; CI runs it without skipping.' : false;
let java;

function run(command, args, timeout = 180_000) {
  const result = spawnSync(command, args, {
    cwd: root, encoding: 'utf8', timeout, maxBuffer: 8 * 1024 * 1024, windowsHide: true,
  });
  assert.equal(result.error, undefined, `${command}: ${result.error || ''}`);
  assert.equal(result.signal, null, `${command} terminated by ${result.signal}:\n${result.stdout}\n${result.stderr}`);
  assert.equal(result.status, 0, `${command} failed:\n${result.stdout}\n${result.stderr}`);
  return result;
}

function executableOnPath(name) {
  for (const directory of (process.env.PATH || '').split(path.delimiter)) {
    const candidate = path.join(directory, name);
    if (existsSync(candidate)) return realpathSync(candidate);
  }
  throw new Error(`Cannot find ${name}; install a JDK or set JAVA_HOME.`);
}

before(() => {
  if (!supported && !required) return;
  assert.equal(process.platform, 'linux', 'NATIVE_JNI_REQUIRED=1 requires a Linux runner; this check cannot be skipped in CI.');
  const javaHome = process.env.JAVA_HOME
    ? path.resolve(process.env.JAVA_HOME)
    : path.dirname(path.dirname(executableOnPath('javac')));
  java = path.join(javaHome, 'bin', 'java');
  const javac = path.join(javaHome, 'bin', 'javac');
  assert.ok(existsSync(path.join(javaHome, 'include', 'jni.h')), `Missing JDK JNI headers in ${javaHome}`);
  assert.ok(existsSync(path.join(javaHome, 'include', 'linux', 'jni_md.h')), `Missing Linux JNI headers in ${javaHome}`);
  mkdirSync(classes, { recursive: true });
  const compiler = process.env.NATIVE_CC || process.env.CC || 'cc';
  const jniIncludes = [`-I${path.join(javaHome, 'include')}`, `-I${path.join(javaHome, 'include', 'linux')}`];
  // Mirror native/CMakeLists.txt: huoyi_quickjs has no visibility preset,
  // CONFIG_VERSION and CONFIG_BIGNUM are the only defines.
  run(compiler, ['-std=gnu11', '-O2', '-g', '-Wall', '-Wextra', '-shared', '-fPIC', '-pthread',
    '-DCONFIG_VERSION="2024-01-13"', '-DCONFIG_BIGNUM',
    ...jniIncludes, `-I${path.join(root, 'native', 'quickjs')}`,
    ...['quickjs.c', 'libregexp.c', 'libunicode.c', 'cutils.c', 'libbf.c', 'huoyi_quickjs.c', 'quickjs_jni.c']
      .map((file) => path.join(root, 'native', 'quickjs', file)),
    '-lm', '-o', quickjsLibrary]);
  // Mirror the shortplay_tempo target: atempo + resample + kissfft.
  run(compiler, ['-std=c11', '-O2', '-g', '-Wall', '-Wextra', '-shared', '-fPIC', '-pthread',
    '-DKISS_FFT_BUILD=1',
    ...jniIncludes,
    `-I${path.join(root, 'native', 'audio_tempo')}`, `-I${path.join(root, 'native', 'third_party', 'kissfft')}`,
    ...['audio_tempo/sp_atempo.c', 'audio_tempo/sp_resample.c',
      'third_party/kissfft/kiss_fft.c', 'third_party/kissfft/kiss_fftr.c',
      'android/tempo_jni_bridge.c']
      .map((file) => path.join(root, 'native', file)),
    '-lm', '-o', tempoLibrary]);
  run(javac, ['--release', '17', '-Xlint:all', '-Werror', '-d', classes,
    path.join(root, 'native', 'tests', 'java', 'com', 'fanren', 'yingshi', 'QuickJSBridge.java')]);
}, { timeout: 240_000 });

test('QuickJS JNI bridge binds under the app package and really evaluates', { skip, timeout: 90_000 }, () => {
  const result = run(java, ['-Xcheck:jni', '-ea', '-cp', classes,
    'com.fanren.yingshi.QuickJSBridge', quickjsLibrary]);
  assert.match(result.stdout, /QUICKJS JNI TEST OK/);
  assert.doesNotMatch(result.stdout + result.stderr,
    /WARNING in native method|FATAL ERROR in native method|JNI WARNING|UnsatisfiedLinkError/,
    'JVM JNI validation reported an error');
});

test('JNI libraries export the app-package symbols and no stale package', { skip }, () => {
  const quickjs = readFileSync(quickjsLibrary);
  assert.ok(quickjs.includes(Buffer.from('Java_com_fanren_yingshi_QuickJSBridge_nativeEval')),
    'libhuoyi_quickjs.so must export the nativeEval symbol for com.fanren.yingshi.QuickJSBridge');
  assert.ok(quickjs.includes(Buffer.from('com/fanren/yingshi/QuickJSBridge')),
    'libhuoyi_quickjs.so must carry the FindClass string for the app bridge class');
  assert.ok(!quickjs.includes(Buffer.from('fanrenxiuxianguanyingchuan')),
    'libhuoyi_quickjs.so still carries the previous app package name');
  const tempo = readFileSync(tempoLibrary);
  assert.ok(tempo.includes(Buffer.from('Java_com_fanren_yingshi_SpeechTempo_nativeCreateChain')),
    'libshortplay_tempo.so must export the SpeechTempo symbols for com.fanren.yingshi');
  assert.ok(!tempo.includes(Buffer.from('fanrenxiuxianguanyingchuan')),
    'libshortplay_tempo.so still carries the previous app package name');
});
