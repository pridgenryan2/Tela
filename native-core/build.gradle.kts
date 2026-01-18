plugins {
    alias(libs.plugins.android.library)
}

android {
    namespace = "com.tela.nativecore"
    compileSdk = 36

    defaultConfig {
        minSdk = 28
        externalNativeBuild {
            cmake {
                cppFlags += "-std=c++17"
            }
        }
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/CMakeLists.txt")
        }
    }
}
