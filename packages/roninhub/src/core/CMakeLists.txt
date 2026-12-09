add_library(roninhub-core STATIC version.cpp)
target_include_directories(roninhub-core PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_compile_definitions(roninhub-core PUBLIC RONINHUB_VERSION="${PROJECT_VERSION}")
target_link_libraries(roninhub-core PUBLIC Qt6::Core)
