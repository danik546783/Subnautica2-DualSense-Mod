cmake_minimum_required(VERSION 3.22)
project(DSXBridge LANGUAGES CXX)

if(NOT WIN32 OR NOT CMAKE_CXX_COMPILER_ID STREQUAL "MSVC"
   OR NOT CMAKE_CXX_COMPILER_ARCHITECTURE_ID STREQUAL "x64")
    message(FATAL_ERROR "DSXBridge requires MSVC targeting Windows x64. Use -A x64 with the Visual Studio generator.")
endif()

if(NOT CMAKE_CONFIGURATION_TYPES AND NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "Build configuration" FORCE)
endif()

add_library(DSXBridge SHARED src/DSXBridge.cpp src/Profiles.cpp)
target_compile_features(DSXBridge PRIVATE cxx_std_17)
target_compile_definitions(DSXBridge PRIVATE WIN32_LEAN_AND_MEAN NOMINMAX UNICODE _UNICODE)
target_compile_options(DSXBridge PRIVATE /W4 /permissive- /utf-8)
target_link_libraries(DSXBridge PRIVATE Ws2_32 Comctl32 Comdlg32 Gdi32 User32)
set_target_properties(DSXBridge PROPERTIES
    CXX_EXTENSIONS OFF
    MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>"
)

set(mod_root "mods/Subnautica2DualSense")
set(mod_scripts "${mod_root}/scripts")
install(FILES "$<TARGET_FILE:DSXBridge>" DESTINATION "${mod_scripts}" RENAME DSXBridgeImpact.dll)
install(FILES "${mod_scripts}/main.lua" "${mod_scripts}/config.lua" "${mod_scripts}/json.lua" DESTINATION "${mod_scripts}")
install(FILES "${mod_root}/schema.json" DESTINATION "${mod_root}")
install(DIRECTORY "${mod_root}/profiles" DESTINATION "${mod_root}" FILES_MATCHING PATTERN "*.json")
install(FILES LICENSE DESTINATION "${mod_root}")
install(FILES src/third_party/picojson.LICENSE DESTINATION "${mod_root}/licenses")

include(CTest)
if(BUILD_TESTING)
    add_executable(ProfileTests tests/ProfileTests.cpp src/Profiles.cpp)
    target_include_directories(ProfileTests PRIVATE src)
    target_compile_features(ProfileTests PRIVATE cxx_std_17)
    target_compile_definitions(ProfileTests PRIVATE WIN32_LEAN_AND_MEAN NOMINMAX)
    target_compile_options(ProfileTests PRIVATE /W4 /permissive- /utf-8)
    add_test(NAME ProfileTests COMMAND ProfileTests "${CMAKE_CURRENT_SOURCE_DIR}/${mod_root}")
endif()
