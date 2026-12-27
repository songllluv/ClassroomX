cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

set(NATIVE_DLL_RESOURCE "${CMAKE_CURRENT_BINARY_DIR}/classroomx_native.rc")
add_custom_command(
  OUTPUT "${NATIVE_DLL_RESOURCE}"
  COMMAND ${CMAKE_COMMAND}
    -DINPUT_DLL=$<TARGET_FILE:classroomx_native>
    -DOUTPUT_RC=${NATIVE_DLL_RESOURCE}
    -P "${CMAKE_SOURCE_DIR}/native/embed_dll_resource.cmake"
  DEPENDS classroomx_native
    "${CMAKE_SOURCE_DIR}/native/embed_dll_resource.cmake"
  VERBATIM
)
set_source_files_properties("${NATIVE_DLL_RESOURCE}" PROPERTIES GENERATED TRUE)

add_executable(${BINARY_NAME} WIN32
  "flutter_window.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
  "native_dll_loader.cpp"
  "native_dll_loader.h"
  "broadcast_manager.cpp"
  "broadcast_manager.h"
  "system_tools.cpp"
  "system_tools.h"
  "${NATIVE_DLL_RESOURCE}"
)

apply_standard_settings(${BINARY_NAME})

target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")
target_compile_definitions(${BINARY_NAME} PRIVATE
  "CLASSROOMX_USE_EMBEDDED_NATIVE_DLL"
)

target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
target_link_libraries(${BINARY_NAME} PRIVATE "shell32.lib")
target_link_libraries(${BINARY_NAME} PRIVATE "comdlg32.lib")
target_link_libraries(${BINARY_NAME} PRIVATE "psapi.lib")
target_link_libraries(${BINARY_NAME} PRIVATE "advapi32.lib")
target_link_libraries(${BINARY_NAME} PRIVATE "version.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}" "${CMAKE_CURRENT_SOURCE_DIR}" "${CMAKE_CURRENT_SOURCE_DIR}/../native")
add_dependencies(${BINARY_NAME} flutter_assemble)
