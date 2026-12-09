qt_add_executable(roninhub main.cpp cli.cpp windowbus.h windowbus.cpp)
target_link_libraries(roninhub PRIVATE roninhub-core roninhub-ui roninhub-uiplugin Qt6::Gui Qt6::Quick Qt6::QuickControls2 Qt6::DBus)
install(TARGETS roninhub RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
