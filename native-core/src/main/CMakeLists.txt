cmake_minimum_required(VERSION 3.22.1)
project("tela-native-core")

add_library(
    tela-core
    SHARED
    native_stub.cpp
)

find_library(
    log-lib
    log
)

target_link_libraries(
    tela-core
    ${log-lib}
)
