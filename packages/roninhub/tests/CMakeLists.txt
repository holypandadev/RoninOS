function(roninhub_test name)
    qt_add_executable(${name} ${name}.cpp)
    target_link_libraries(${name} PRIVATE roninhub-core Qt6::Test ${ARGN})
    target_compile_definitions(${name} PRIVATE FIXTURES="${CMAKE_CURRENT_SOURCE_DIR}/fixtures")
    add_test(NAME ${name} COMMAND ${name})
    set_tests_properties(${name} PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endfunction()

roninhub_test(tst_smoke roninhub-ui roninhub-uiplugin Qt6::Quick)
