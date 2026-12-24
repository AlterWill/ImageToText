cmake_minimum_required(VERSION 3.16)

project(ImageText LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

find_package(PkgConfig REQUIRED)
pkg_check_modules(FFMPEG REQUIRED IMPORTED_TARGET
    libavformat
    libavcodec
    libavutil
    libswscale
)

set(CMAKE_POSITION_INDEPENDENT_CODE ON)

add_library(ffmpeg_image STATIC ffmpeg_image.cpp)
target_include_directories(ffmpeg_image PUBLIC ${FFMPEG_INCLUDE_DIRS})
target_link_libraries(ffmpeg_image PUBLIC PkgConfig::FFMPEG)
target_compile_options(ffmpeg_image PRIVATE
    -Wall
    -Wextra
    -fno-exceptions
    -fno-rtti
    -O3
)

set_target_properties(ffmpeg_image PROPERTIES
    ARCHIVE_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}"
)
