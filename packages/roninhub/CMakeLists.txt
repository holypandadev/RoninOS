cmake_minimum_required(VERSION 3.25)
project(roninhub VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
include(GNUInstallDirs)

find_package(Qt6 6.8 REQUIRED COMPONENTS Core Gui Qml Quick QuickControls2 DBus Test)
qt_standard_project_setup(REQUIRES 6.8)

add_subdirectory(src/core)
add_subdirectory(qml)
add_subdirectory(src)

enable_testing()
add_subdirectory(tests)

install(FILES data/org.roninos.Hub.desktop DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
install(FILES data/org.roninos.Hub.metainfo.xml DESTINATION ${CMAKE_INSTALL_DATADIR}/metainfo)
install(FILES data/org.roninos.Hub.svg DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/hicolor/scalable/apps)
