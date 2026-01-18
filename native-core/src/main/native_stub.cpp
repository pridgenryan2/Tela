#include <jni.h>

extern "C" JNIEXPORT jint JNICALL
Java_com_tela_nativecore_NativeStub_version(JNIEnv *, jobject) {
    return 1;
}
