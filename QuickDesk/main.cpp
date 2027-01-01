// Copyright 2026 QuickDesk Authors
// QuickDesk Qt Application Entry Point

#include <QApplication>
#include <QElapsedTimer>
#include <QFile>
#include <QFontDatabase>
#include <QIcon>
#include <QLocalServer>
#include <QLocalSocket>
#include <QMessageBox>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QSharedMemory>
#include <QThread>
#include <QJSEngine>
#include <QtQuickControls2/QQuickStyle>

#include "core/localconfigcenter.h"
#include "core/userdatacenter.h"
#include "infra/autostart/autostartmanager.h"
#include "infra/env/applicationcontext.h"
#include "infra/log/log.h"

#include "api/OcrEngine.h"
#include "controller/MainController.h"
#include "manager/ServerManager.h"
#include "manager/HostManager.h"
#include "manager/ClientManager.h"
#include "manager/SharedMemoryManager.h"
#include "component/VideoFrameProvider.h"
#include "component/KeycodeMapper.h"
#include "component/CursorImageProvider.h"
#include "component/SystemTrayManager.h"
#include "component/ScreenGeometryProvider.h"
#include "viewmodel/configviewmodel.h"
#include "viewmodel/connectionlistmodel.h"
#include "language/languagemanage.h"
#include "common/ProcessStatus.h"

#ifdef Q_OS_WIN
#include <qt_windows.h>
#endif

namespace {

// Per user, because local server names are shared by everyone on the PC.
QString instanceServerName()
{
    return "quick_coder_qdsm_" + qEnvironmentVariable("USERNAME", qEnvironmentVariable("USER"));
}

// Closing the window only hides it in the tray, so starting the app again has
// to bring it back. True once the running copy has answered.
bool showRunningInstance()
{
#ifdef Q_OS_WIN
    // Windows only lets the program the user just started hand over the focus.
    AllowSetForegroundWindow(ASFW_ANY);
#endif
    QLocalSocket socket;
    socket.connectToServer(instanceServerName());
    return socket.waitForConnected(1000) && socket.waitForReadyRead(1000);
}

}  // namespace

int main(int argc, char *argv[])
{
    QApplication::setHighDpiScaleFactorRoundingPolicy(
        Qt::HighDpiScaleFactorRoundingPolicy::PassThrough);

    QApplication app(argc, argv);

    QSharedMemory sharedMemory("quick_coder_qdsm");
    // attach成功说明已经create过了: show that copy, or wait if it is still quitting.
    QElapsedTimer waited;
    waited.start();
    while (sharedMemory.attach()) {
        sharedMemory.detach();
        if (showRunningInstance()) {
            return 0;
        }
        if (waited.hasExpired(8000)) {
            QMessageBox::warning(nullptr, "DialPOS Support",
                "DialPOS Support is already running but does not answer.\n"
#ifdef Q_OS_MACOS
                "Press Option+Command+Esc, force it to quit, then start it again."
#else
                "End it in Task Manager, then start it again."
#endif
                );
            return 0;
        }
        QThread::msleep(200);
    }
    sharedMemory.create(1);

    // 设置应用图标
    app.setWindowIcon(QIcon(":/QuickDesk.ico"));

#ifdef Q_OS_WIN
    // Settings, saved devices and this computer's identity live in %APPDATA%\QuickDesk. Windows takes that
    // name from the program file, which is DialPOS-Support.exe now, so it is set here to keep using them.
    app.setApplicationName("QuickDesk");
#endif

    // infra
    infra::ApplicationContext::instance().init();
    infra::Log::instance().init(infra::ApplicationContext::instance().logPath());
    LOG_INFO("start app {}, log level:{} ********", infra::ApplicationContext::instance().applicationName().toStdString(), SPDLOG_ACTIVE_LEVEL);
    infra::ApplicationContext::instance().setApplicationVersion(APP_VERSION_STR);
    LOG_INFO("current version:{}", infra::ApplicationContext::instance().applicationVersion().toStdString());

    // QML FileDialog需要这个
    // 放在ApplicationContext::init后面设置，否则OrganizationName会包含在QStandardPaths::AppLocalDataLocation目录中
    app.setOrganizationName("QuickCoder");
    app.setApplicationName("QuickDesk");

    // 设置 Qt Quick Controls 使用 Basic 样式（允许完全自定义）
    QQuickStyle::setStyle("Basic");
    
    LOG_INFO("DialPOS Support starting...");
    LOG_INFO("Qt version: {}", qVersion());

    core::LocalConfigCenter::instance().init();
    core::UserDataCenter::instance().init();
    LanguageManage::instance().init();

#ifdef Q_OS_WIN
    // This computer can only be reached while the app runs, so an installed app starts with Windows
    // until the user turns that off in Settings.
    if (!core::LocalConfigCenter::instance().autoStartDefaultSet()
        && QFile::exists(QCoreApplication::applicationDirPath() + "/unins000.exe")) {
        const bool on = infra::AutoStartManager::setAutoStartEnabled(true);
        LOG_INFO("start with Windows turned on: {}", on);
        core::LocalConfigCenter::instance().setAutoStartDefaultSet(on);
    }
#endif

    // Register C++ types for QML
    qmlRegisterType<ConfigViewModel>("QuickDesk", 1, 0, "ConfigViewModel");
    qmlRegisterType<quickdesk::MainController>("QuickDesk", 1, 0, "MainController");
    qmlRegisterUncreatableType<quickdesk::ServerManager>("QuickDesk", 1, 0, "ServerManager",
        "ServerManager is accessed through MainController");
    qmlRegisterUncreatableType<quickdesk::HostManager>("QuickDesk", 1, 0, "HostManager",
        "HostManager is accessed through MainController");
    qmlRegisterUncreatableType<quickdesk::ClientManager>("QuickDesk", 1, 0, "ClientManager",
        "ClientManager is accessed through MainController");
    qmlRegisterUncreatableType<quickdesk::SharedMemoryManager>("QuickDesk", 1, 0, "SharedMemoryManager",
        "SharedMemoryManager is accessed through ClientManager");
    qmlRegisterType<quickdesk::VideoFrameProvider>("QuickDesk", 1, 0, "VideoFrameProvider");
    qmlRegisterType<quickdesk::ConnectionListModel>("QuickDesk", 1, 0, "ConnectionListModel");
    
    // Register enums for QML
    qmlRegisterUncreatableType<quickdesk::ProcessStatus>("QuickDesk", 1, 0, "ProcessStatus",
        "ProcessStatus is an enum container");
    qmlRegisterUncreatableType<quickdesk::ServerStatus>("QuickDesk", 1, 0, "ServerStatus",
        "ServerStatus is an enum container");
    qmlRegisterUncreatableType<quickdesk::RtcStatus>("QuickDesk", 1, 0, "RtcStatus",
        "RtcStatus is an enum container");
    qmlRegisterUncreatableType<quickdesk::HostLaunchMode>("QuickDesk", 1, 0, "HostLaunchMode",
        "HostLaunchMode is an enum container");
    
    // Register KeyboardStateTracker as singleton
    qmlRegisterSingletonType<quickdesk::KeyboardStateTracker>("QuickDesk", 1, 0, "KeyboardStateTracker",
        [](QQmlEngine*, QJSEngine*) -> QObject* {
            return &quickdesk::KeyboardStateTracker::instance();
        });
    
    // Register LanguageManage as singleton
    qmlRegisterSingletonType<LanguageManage>("QuickDesk", 1, 0, "LanguageManage",
        [](QQmlEngine*, QJSEngine*) -> QObject* {
            return &LanguageManage::instance();
        });

    // Register SystemTrayManager as singleton
    qmlRegisterSingletonType<quickdesk::SystemTrayManager>("QuickDesk", 1, 0, "SystemTrayManager",
        [](QQmlEngine*, QJSEngine*) -> QObject* {
            auto* mgr = &quickdesk::SystemTrayManager::instance();
            QJSEngine::setObjectOwnership(mgr, QJSEngine::CppOwnership);
            return mgr;
        });

    // Register ScreenGeometryProvider as singleton
    qmlRegisterSingletonType<quickdesk::ScreenGeometryProvider>("QuickDesk", 1, 0, "ScreenGeometryProvider",
        [](QQmlEngine*, QJSEngine*) -> QObject* {
            auto* provider = &quickdesk::ScreenGeometryProvider::instance();
            QJSEngine::setObjectOwnership(provider, QJSEngine::CppOwnership);
            return provider;
        });

    QQmlApplicationEngine engine;
    
    // Register cursor image provider
    engine.addImageProvider("cursor", new quickdesk::CursorImageProvider());
    
    // Expose version to QML
    engine.rootContext()->setContextProperty("APP_VERSION", APP_VERSION_STR);

    // Shown on the About page
    QFile licenses(":/THIRD_PARTY_LICENSES");
    if (licenses.open(QIODevice::ReadOnly | QIODevice::Text)) {
        engine.rootContext()->setContextProperty("THIRD_PARTY_LICENSES", QString::fromUtf8(licenses.readAll()));
    }
    
    QFontDatabase::addApplicationFont(":/font/SegoeFluentIcons.ttf");

    // Handle QML creation failures
    QObject::connect(&engine, &QQmlApplicationEngine::objectCreationFailed,
        &app, []() {
            LOG_CRITICAL("QML object creation failed!");
            QCoreApplication::exit(-1);
        },
        Qt::QueuedConnection);

    // Load main QML
    engine.loadFromModule("QuickDesk", "MainWindow");
    LOG_INFO("DialPOS Support started successfully");

    QLocalServer instanceServer;
    QObject::connect(&instanceServer, &QLocalServer::newConnection, &app, [&instanceServer]() {
        while (QLocalSocket* socket = instanceServer.nextPendingConnection()) {
            QObject::connect(socket, &QLocalSocket::disconnected, socket, &QObject::deleteLater);
            LOG_INFO("started again, showing the window");
            Q_EMIT quickdesk::SystemTrayManager::instance().showWindowRequested();
            socket->write("1");
            socket->flush();
        }
    });
    QLocalServer::removeServer(instanceServerName());
    instanceServer.setSocketOptions(QLocalServer::UserAccessOption);
    if (!instanceServer.listen(instanceServerName())) {
        LOG_WARN("instance server: {}", instanceServer.errorString().toStdString());
    }

    int runRet = app.exec();

    quickdesk::OcrEngine::instance().uninitialize();

    LOG_INFO("DialPOS Support exiting with code {}", runRet);

    return runRet;
}
