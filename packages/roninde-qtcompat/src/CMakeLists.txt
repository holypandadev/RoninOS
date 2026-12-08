cmake_minimum_required(VERSION 3.24)
project(roninde-qtcompat LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 17)
find_package(Qt6 6.8 REQUIRED COMPONENTS Core Qml)
qt_standard_project_setup()

# Qt.labs.synchronizer: Synchronizer, as Qt 6.10 has it, for Qt 6.8.
qt_add_qml_module(synchronizer
    URI Qt.labs.synchronizer
    VERSION 1.0
    PLUGIN_TARGET synchronizerplugin
    OUTPUT_DIRECTORY Qt/labs/synchronizer
    SOURCES synchronizer.h synchronizer.cpp
)
target_link_libraries(synchronizer PRIVATE Qt6::Core Qt6::Qml)

set(qmldir_install "${CMAKE_INSTALL_LIBDIR}/qt6/qml/Qt/labs/synchronizer")
install(TARGETS synchronizer synchronizerplugin
    LIBRARY DESTINATION "${qmldir_install}"
    ARCHIVE DESTINATION "${qmldir_install}")
install(FILES
    "${CMAKE_CURRENT_BINARY_DIR}/Qt/labs/synchronizer/qmldir"
    "${CMAKE_CURRENT_BINARY_DIR}/Qt/labs/synchronizer/synchronizer.qmltypes"
    DESTINATION "${qmldir_install}")

# RoninDE.Compat: QML types newer Qt has that RoninDE uses (RectangularShadow, Qt 6.9).
install(FILES compat/qmldir compat/RectangularShadow.qml
    DESTINATION "${CMAKE_INSTALL_LIBDIR}/qt6/qml/RoninDE/Compat")
