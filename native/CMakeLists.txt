cmake_minimum_required(VERSION 3.16)
project(serene_core VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)

option(SERENE_WITH_LIBRAW "Giải mã RAW bằng LibRaw" OFF)
option(SERENE_WITH_ONNX "Chạy AI bằng ONNX Runtime" OFF)

add_library(serene_core SHARED src/color.cpp src/core.cpp)
target_include_directories(serene_core PUBLIC include)

if(SERENE_WITH_LIBRAW)
  find_package(libraw CONFIG REQUIRED)
  target_compile_definitions(serene_core PRIVATE SERENE_WITH_LIBRAW)
  target_link_libraries(serene_core PRIVATE libraw::raw)
endif()

if(SERENE_WITH_ONNX)
  find_package(onnxruntime CONFIG REQUIRED)
  target_compile_definitions(serene_core PRIVATE SERENE_WITH_ONNX)
  target_link_libraries(serene_core PRIVATE onnxruntime::onnxruntime)
endif()

if(MSVC)
  target_compile_options(serene_core PRIVATE /W4 /O2 /utf-8)
else()
  target_compile_options(serene_core PRIVATE -Wall -Wextra -O3)
endif()

enable_testing()
add_executable(serene_core_test tests/test_core.cpp)
target_link_libraries(serene_core_test PRIVATE serene_core)
add_test(NAME serene_core_test COMMAND serene_core_test)
