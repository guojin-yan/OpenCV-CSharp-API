cmake_minimum_required(VERSION 3.24)
project(OpenCvCodecLibFuzzer LANGUAGES CXX)

if(NOT CMAKE_CXX_COMPILER_ID MATCHES "Clang")
    message(FATAL_ERROR "OpenCV codec fuzz targets require Clang libFuzzer.")
endif()

# OpenCV's static export names this system codec target without importing it.
find_package(OpenEXR 3 CONFIG REQUIRED)
find_package(OpenCV 5.1.0 EXACT REQUIRED COMPONENTS core imgproc imgcodecs)

add_executable(codec_fuzz_seed_generator SeedGenerator.cpp)
target_compile_features(codec_fuzz_seed_generator PRIVATE cxx_std_17)
target_link_libraries(codec_fuzz_seed_generator PRIVATE ${OpenCV_LIBS})
target_link_options(codec_fuzz_seed_generator PRIVATE -fsanitize=fuzzer-no-link,address,undefined)

add_executable(opencv_imdecode_fuzzer ImDecodeFuzzer.cpp)
target_compile_features(opencv_imdecode_fuzzer PRIVATE cxx_std_17)
target_compile_options(opencv_imdecode_fuzzer PRIVATE -fsanitize=fuzzer-no-link,address,undefined -fno-omit-frame-pointer)
target_link_options(opencv_imdecode_fuzzer PRIVATE -fsanitize=fuzzer,address,undefined)
target_link_libraries(opencv_imdecode_fuzzer PRIVATE ${OpenCV_LIBS})
