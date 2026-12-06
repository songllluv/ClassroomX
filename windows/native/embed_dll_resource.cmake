if(NOT DEFINED INPUT_DLL OR NOT DEFINED OUTPUT_RC)
  message(FATAL_ERROR "INPUT_DLL and OUTPUT_RC are required")
endif()

if(NOT EXISTS "${INPUT_DLL}")
  message(FATAL_ERROR "Native DLL was not built: ${INPUT_DLL}")
endif()

file(TO_CMAKE_PATH "${INPUT_DLL}" DLL_RESOURCE_PATH)
file(WRITE "${OUTPUT_RC}"
  "#include \"resource.h\"\n"
  "IDR_CLASSROOMX_NATIVE_DLL RCDATA \"${DLL_RESOURCE_PATH}\"\n"
)
