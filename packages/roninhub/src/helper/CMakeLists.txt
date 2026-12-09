
add_library(roninhub-helperlib STATIC rules.cpp)
target_include_directories(roninhub-helperlib PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(roninhub-helperlib PUBLIC Qt6::Core roninhub-core)

qt_add_executable(roninhub-helper main.cpp service.cpp aptrunner.cpp)
target_link_libraries(roninhub-helper PRIVATE roninhub-helperlib roninhub-core Qt6::DBus)
install(TARGETS roninhub-helper RUNTIME DESTINATION libexec)  # the D-Bus service file names /usr/libexec
