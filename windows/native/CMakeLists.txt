add_library(classroomx_native SHARED EXCLUDE_FROM_ALL
  "display_affinity.cpp"
  "display_affinity.h"
  "native_api.cpp"
  "overlay_manager.cpp"
  "overlay_manager.h"
  "process_monitor.cpp"
  "process_monitor.h"
)

target_compile_features(classroomx_native PRIVATE cxx_std_17)
target_compile_definitions(classroomx_native PRIVATE
  UNICODE
  _UNICODE
  NOMINMAX
  CLASSROOMX_NATIVE_EXPORTS
)
target_compile_options(classroomx_native PRIVATE /W4 /WX /wd4100 /EHsc)
target_include_directories(classroomx_native PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
target_link_libraries(classroomx_native PRIVATE user32 gdi32)
if(MSVC)
  # The DLL is embedded into classroomx.exe, so its size counts twice.
  target_compile_options(classroomx_native PRIVATE
    "$<$<CONFIG:Release>:/GL>"
    "$<$<CONFIG:Release>:/Gw>"
  )
  target_link_options(classroomx_native PRIVATE
    "$<$<CONFIG:Release>:/LTCG>"
    "$<$<CONFIG:Release>:/OPT:REF>"
    "$<$<CONFIG:Release>:/OPT:ICF>"
  )
endif()

set_target_properties(classroomx_native PROPERTIES
  OUTPUT_NAME "ClassroomX.Native"
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/bin/$<CONFIG>"
  LIBRARY_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/bin/$<CONFIG>"
  ARCHIVE_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/lib/$<CONFIG>"
)
