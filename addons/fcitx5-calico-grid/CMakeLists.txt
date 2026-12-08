cmake_minimum_required(VERSION 3.16)
project(fcitx5-calico-grid VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

find_package(Fcitx5Core REQUIRED)
find_package(Fcitx5ModuleDBus REQUIRED)
include(GNUInstallDirs)

add_fcitx5_addon(calicogrid calico-grid.cpp)
target_link_libraries(calicogrid PRIVATE Fcitx5::Core Fcitx5::Module::DBus)

install(TARGETS calicogrid DESTINATION "${FCITX_INSTALL_ADDONDIR}")
install(FILES calicogrid.conf DESTINATION "${FCITX_INSTALL_PKGDATADIR}/addon")
