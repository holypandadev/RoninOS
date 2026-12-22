
# The packages RoninHub never removes: one list, read by the helper (built in) and by the boot
# repair (installed to /usr/share/roninhub)
set(protected_list ${PROJECT_SOURCE_DIR}/data/protected-packages)
file(READ ${protected_list} RONINHUB_PROTECTED)
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${protected_list})
# The apps RoninOS preinstalls that may be removed: the helper's own copy, never the client's word
set(removable_list ${PROJECT_SOURCE_DIR}/data/removable-apps)
file(READ ${removable_list} RONINHUB_REMOVABLE)
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${removable_list})
configure_file(protected.cpp.in ${CMAKE_CURRENT_BINARY_DIR}/protected.cpp @ONLY)
add_library(roninhub-helperlib STATIC rules.cpp diskjobs.h diskjobs.cpp ${CMAKE_CURRENT_BINARY_DIR}/protected.cpp)
target_include_directories(roninhub-helperlib PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(roninhub-helperlib PUBLIC Qt6::Core roninhub-core)

qt_add_executable(roninhub-helper main.cpp service.cpp aptrunner.cpp)
target_link_libraries(roninhub-helper PRIVATE roninhub-helperlib roninhub-core Qt6::DBus)
install(TARGETS roninhub-helper RUNTIME DESTINATION libexec)  # the D-Bus service file names /usr/libexec
