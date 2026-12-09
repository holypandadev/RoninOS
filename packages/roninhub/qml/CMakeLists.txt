qt_add_library(roninhub-ui STATIC)
qt_add_qml_module(roninhub-ui
    URI RoninHub
    OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/RoninHub
    VERSION 1.0
    QML_FILES Main.qml
)
target_link_libraries(roninhub-ui PRIVATE Qt6::Quick Qt6::QuickControls2)
