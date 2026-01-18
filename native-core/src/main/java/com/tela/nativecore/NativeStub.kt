package com.tela.nativecore

class NativeStub {
    external fun version(): Int

    companion object {
        init {
            System.loadLibrary("tela-core")
        }
    }
}
