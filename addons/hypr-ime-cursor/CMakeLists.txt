# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
cmake_minimum_required(VERSION 3.27)

project(hypr-ime-cursor
    DESCRIPTION "Hyprland plugin exporting native Wayland IME cursor coordinates over IPC"
    VERSION 0.1.0
)

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

find_package(PkgConfig REQUIRED)
pkg_check_modules(deps REQUIRED IMPORTED_TARGET
    hyprland
    wayland-server
)

add_library(hypr-ime-cursor SHARED main.cpp)
target_link_libraries(hypr-ime-cursor PRIVATE ${CMAKE_DL_LIBS} PkgConfig::deps)
target_compile_options(hypr-ime-cursor PRIVATE -Wall -Wextra -Wno-unused-parameter)

install(TARGETS hypr-ime-cursor LIBRARY DESTINATION lib)
