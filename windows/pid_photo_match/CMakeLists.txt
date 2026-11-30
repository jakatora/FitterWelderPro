cmake_minimum_required(VERSION 3.16)
project(fitter_pid_photo_match LANGUAGES C CXX)
include(FetchContent)
# Isolate these options from Flutter and its other native plugins.
set(BUILD_LIST core,imgproc,flann,features2d,calib3d CACHE STRING "" FORCE)
foreach(option BUILD_SHARED_LIBS BUILD_TESTS BUILD_PERF_TESTS BUILD_EXAMPLES BUILD_DOCS
        BUILD_opencv_apps BUILD_JAVA BUILD_opencv_python3 BUILD_PACKAGE
        WITH_IPP WITH_ITT WITH_OPENCL WITH_OPENMP WITH_TBB WITH_EIGEN WITH_LAPACK
        WITH_FFMPEG WITH_GSTREAMER WITH_MSMF WITH_DSHOW WITH_DIRECTX WITH_PROTOBUF)
  set(${option} OFF CACHE BOOL "" FORCE)
endforeach()
set(CPU_DISPATCH "" CACHE STRING "" FORCE)
set(BUILD_WITH_STATIC_CRT ON CACHE BOOL "" FORCE)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
FetchContent_Declare(opencv
  URL https://codeload.github.com/opencv/opencv/tar.gz/refs/tags/4.13.0
  URL_HASH SHA256=1d40ca017ea51c533cf9fd5cbde5b5fe7ae248291ddf2af99d4c17cf8e13017d)
FetchContent_MakeAvailable(opencv)
add_executable(PidPhotoMatch WIN32 main.cpp inline_pumps.cpp)
target_compile_features(PidPhotoMatch PRIVATE cxx_std_17)
target_include_directories(PidPhotoMatch PRIVATE
  ${opencv_BINARY_DIR} ${CMAKE_BINARY_DIR}
  ${opencv_SOURCE_DIR}/modules/core/include ${opencv_SOURCE_DIR}/modules/imgproc/include
  ${opencv_SOURCE_DIR}/modules/features2d/include ${opencv_SOURCE_DIR}/modules/calib3d/include
  ${opencv_SOURCE_DIR}/modules/flann/include)
target_link_libraries(PidPhotoMatch PRIVATE opencv_calib3d opencv_features2d opencv_imgproc opencv_core)
set_target_properties(PidPhotoMatch PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/tool")
configure_file("${opencv_SOURCE_DIR}/LICENSE" "${CMAKE_BINARY_DIR}/OpenCV-LICENSE.txt" COPYONLY)
