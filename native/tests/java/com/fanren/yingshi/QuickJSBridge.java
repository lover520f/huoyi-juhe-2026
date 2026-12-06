package com.fanren.yingshi;

/**
 * Host-side JNI harness for the production QuickJS bridge
 * (native/quickjs/quickjs_jni.c). The class name and package are the
 * point of the test: the C file binds nativeEval by the static JNI
 * symbol Java_com_fanren_yingshi_QuickJSBridge_nativeEval and resolves
 * the five host callbacks below by FindClass("com/fanren/yingshi/
 * QuickJSBridge") + GetStaticMethodID, exactly as the Android
 * QuickJSBridge.kt declares them (@JvmStatic on the companion puts
 * them on the outer class). If the C side ever carries another
 * package name again, calling nativeEval here throws
 * UnsatisfiedLinkError and the callbacks resolve to nothing, so this
 * harness fails instead of shipping a silently dead JS engine.
 */
public class QuickJSBridge {
    public static native String nativeEval(String script, int timeoutMs);

    public static String fetch(String url) {
        return "FETCHED:" + url;
    }

    public static String requestJson(String arg) {
        return "REQUESTED:" + arg;
    }

    public static String pdfaJson(String arg) {
        return "[\"PDFA\"]";
    }

    public static String pdfhJson(String arg) {
        return "PDFH";
    }

    public static String pdJson(String arg) {
        return "PD";
    }

    private static void expect(String label, String actual, String needle) {
        if (actual == null || !actual.contains(needle)) {
            throw new AssertionError(label + ": expected " + needle + " in " + actual);
        }
        System.out.println(label + " -> " + actual);
    }

    public static void main(String[] args) {
        System.load(args[0]);

        // Plain evaluation: proves the JNI symbol binds and the engine runs.
        expect("eval-arith", nativeEval("1+1", 3000), "\"ok\":true");
        expect("eval-arith", nativeEval("1+1", 3000), "\"result\":2");

        // Host callback round-trip: proves FindClass + GetStaticMethodID
        // resolved the fetch stub on this class by name.
        expect("eval-fetch", nativeEval("fetch('https://example.invalid/x')", 3000),
                "FETCHED:https://example.invalid/x");
        expect("eval-pdfh", nativeEval("pdfh('<p>x</p>','p')", 3000), "PDFH");

        // A throwing script must come back as an ok:false envelope, not
        // as a JVM-level failure.
        expect("eval-error", nativeEval("throw new Error('boom-host-test')", 3000),
                "\"ok\":false");
        expect("eval-error", nativeEval("throw new Error('boom-host-test')", 3000),
                "boom-host-test");

        System.out.println("QUICKJS JNI TEST OK");
    }
}
