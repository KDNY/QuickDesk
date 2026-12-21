cmake_minimum_required(VERSION 3.22)
project(QuickDeskFileTransferTests LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
find_package(Qt6 REQUIRED COMPONENTS Core Gui Test)
add_executable(file_transfer_test
    file_transfer_test.cpp
    ../../QuickDesk/src/manager/FileTransferQueue.cpp
    ../../QuickDesk/src/manager/FileTransferQueue.h
)
target_include_directories(file_transfer_test PRIVATE ../../QuickDesk/src/manager)
target_link_libraries(file_transfer_test PRIVATE Qt6::Core Qt6::Gui Qt6::Test)
if(MSVC)
    target_compile_options(file_transfer_test PRIVATE /utf-8)
endif()
enable_testing()
add_test(NAME file_transfer_state_machine COMMAND file_transfer_test)
set_tests_properties(file_transfer_state_machine PROPERTIES
    TIMEOUT 30 ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
if(WIN32)
    set_tests_properties(file_transfer_state_machine PROPERTIES
        ENVIRONMENT_MODIFICATION "PATH=path_list_prepend:$<TARGET_FILE_DIR:Qt6::Core>")
endif()

add_executable(local_file_browser_test
    local_file_browser_test.cpp
    ../../QuickDesk/src/manager/LocalFileBrowser.cpp
)
target_include_directories(local_file_browser_test PRIVATE ../../QuickDesk/src/manager)
target_link_libraries(local_file_browser_test PRIVATE Qt6::Core)
if(MSVC)
    target_compile_options(local_file_browser_test PRIVATE /utf-8)
endif()
add_test(NAME file_browser_local_listing COMMAND local_file_browser_test)
set_tests_properties(file_browser_local_listing PROPERTIES TIMEOUT 30)
if(WIN32)
    set_tests_properties(file_browser_local_listing PROPERTIES
        ENVIRONMENT_MODIFICATION "PATH=path_list_prepend:$<TARGET_FILE_DIR:Qt6::Core>")
endif()

# Access codes in the app's local databases.
find_package(Qt6 REQUIRED COMPONENTS Sql)
include(FetchContent)
FetchContent_Declare(spdlog GIT_REPOSITORY https://github.com/gabime/spdlog.git GIT_TAG ad0e89c)
FetchContent_MakeAvailable(spdlog)
set(QD_APP ../../QuickDesk)
add_executable(access_code_storage_test
    access_code_storage_test.cpp
    ${QD_APP}/base/util.cpp
    ${QD_APP}/infra/db/dbbase.cpp
    ${QD_APP}/infra/env/applicationcontext.cpp
    ${QD_APP}/infra/log/log.cpp
    ${QD_APP}/src/core/db/appconfigdatabase.cpp
    ${QD_APP}/src/core/db/userdatadatabase.cpp
    ${QD_APP}/src/core/localconfigcenter.cpp
    ${QD_APP}/src/core/localconfigcenter.h
    ${QD_APP}/src/core/secretstore.cpp
    ${QD_APP}/src/core/userdatacenter.cpp
    ${QD_APP}/src/core/userdatacenter.h
    ${QD_APP}/src/manager/RemoteDeviceManager.cpp
    ${QD_APP}/src/manager/RemoteDeviceManager.h
    ${QD_APP}/src/manager/ServerManager.cpp
    ${QD_APP}/src/manager/ServerManager.h
)
target_include_directories(access_code_storage_test PRIVATE ${QD_APP} ${QD_APP}/src)
target_link_libraries(access_code_storage_test PRIVATE Qt6::Core Qt6::Sql spdlog::spdlog)
if(WIN32)
    target_link_libraries(access_code_storage_test PRIVATE crypt32)
elseif(APPLE)
    target_link_libraries(access_code_storage_test PRIVATE "-framework Security" "-framework CoreFoundation")
endif()
if(MSVC)
    target_compile_options(access_code_storage_test PRIVATE /utf-8)
endif()
add_test(NAME access_code_storage COMMAND access_code_storage_test)
set_tests_properties(access_code_storage PROPERTIES TIMEOUT 60)
if(WIN32)
    # qFatal must fail the test, not open a dialog.
    set_tests_properties(access_code_storage PROPERTIES
        ENVIRONMENT "QT_FORCE_STDERR_LOGGING=1"
        ENVIRONMENT_MODIFICATION "PATH=path_list_prepend:$<TARGET_FILE_DIR:Qt6::Core>")
endif()

# This PC in the list of the account signed in on it.
find_package(Qt6 REQUIRED COMPONENTS Network WebSockets)
add_executable(own_device_test
    own_device_test.cpp
    ${QD_APP}/base/util.cpp
    ${QD_APP}/infra/db/dbbase.cpp
    ${QD_APP}/infra/env/applicationcontext.cpp
    ${QD_APP}/infra/http/httprequest.cpp
    ${QD_APP}/infra/http/httprequest.h
    ${QD_APP}/infra/log/log.cpp
    ${QD_APP}/src/core/db/appconfigdatabase.cpp
    ${QD_APP}/src/core/localconfigcenter.cpp
    ${QD_APP}/src/core/localconfigcenter.h
    ${QD_APP}/src/core/secretstore.cpp
    ${QD_APP}/src/manager/AuthManager.cpp
    ${QD_APP}/src/manager/AuthManager.h
    ${QD_APP}/src/manager/CloudDeviceManager.cpp
    ${QD_APP}/src/manager/CloudDeviceManager.h
    ${QD_APP}/src/manager/HostManager.cpp
    ${QD_APP}/src/manager/HostManager.h
    ${QD_APP}/src/manager/NativeMessaging.cpp
    ${QD_APP}/src/manager/NativeMessaging.h
    ${QD_APP}/src/manager/ServerManager.cpp
    ${QD_APP}/src/manager/ServerManager.h
)
target_include_directories(own_device_test PRIVATE ${QD_APP} ${QD_APP}/src)
target_link_libraries(own_device_test PRIVATE Qt6::Core Qt6::Network Qt6::Sql Qt6::WebSockets spdlog::spdlog)
if(WIN32)
    target_link_libraries(own_device_test PRIVATE crypt32)
elseif(APPLE)
    target_link_libraries(own_device_test PRIVATE "-framework Security" "-framework CoreFoundation")
endif()
if(MSVC)
    target_compile_options(own_device_test PRIVATE /utf-8)
endif()
add_test(NAME own_device COMMAND own_device_test)
set_tests_properties(own_device PROPERTIES TIMEOUT 60)
if(WIN32)
    set_tests_properties(own_device PROPERTIES
        ENVIRONMENT "QT_FORCE_STDERR_LOGGING=1"
        ENVIRONMENT_MODIFICATION "PATH=path_list_prepend:$<TARGET_FILE_DIR:Qt6::Core>")
endif()
