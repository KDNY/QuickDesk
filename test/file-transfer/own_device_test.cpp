// Copyright 2026 QuickDesk Authors
// This PC puts itself in the list of the account signed in on it. The server
// is a stand-in with the rules of POST /v1/me/devices.
#include "core/localconfigcenter.h"
#include "core/secretstore.h"
#include "infra/env/applicationcontext.h"
#include "manager/AuthManager.h"
#include "manager/CloudDeviceManager.h"
#include "manager/HostManager.h"
#include "manager/ServerManager.h"
#include <QCoreApplication>
#include <QDir>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStandardPaths>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTimer>
#include <functional>
#include <memory>

#define VERIFY(condition) do { \
    if (!(condition)) qFatal("%s:%d: %s", __FILE__, __LINE__, #condition); \
} while (false)

using namespace quickdesk;

// Not the real store: macOS asks the user before a second program may read the
// key that access_code_storage_test left in the Keychain.
namespace core {
bool isProtectedSecret(const QString&) { return false; }
QString protectSecret(const QString& plain) { return plain; }
QString revealSecret(const QString& stored) { return stored; }
}

static const QString kThisPc = "100000001";

struct Server {
    QTcpServer tcp;
    QString code;       // access code of this PC, as far as the server knows
    QString owner;      // account that has this PC
    QString signedIn;   // account of the session
    int added = 0;      // binds that changed the owner
    int refused = 0;
    int answered = 0;   // all binds

    Server()
    {
        VERIFY(tcp.listen(QHostAddress::LocalHost));
        QObject::connect(&tcp, &QTcpServer::newConnection, [this] {
            QTcpSocket* socket = tcp.nextPendingConnection();
            auto request = std::make_shared<QByteArray>();
            QObject::connect(socket, &QTcpSocket::disconnected, socket, &QObject::deleteLater);
            QObject::connect(socket, &QTcpSocket::readyRead, socket, [this, socket, request] {
                *request += socket->readAll();
                const int end = request->indexOf("\r\n\r\n");
                if (end < 0) return;
                int length = 0;
                for (const auto& line : request->left(end).split('\n')) {
                    if (line.toLower().startsWith("content-length:")) length = line.mid(15).trimmed().toInt();
                }
                const QByteArray body = request->mid(end + 4);
                if (body.size() < length) return;
                QByteArray reply = "{}";
                const int status = answer(request->left(request->indexOf(" HTTP")),
                                          QJsonDocument::fromJson(body).object(), reply);
                socket->write("HTTP/1.1 " + QByteArray::number(status) + " X\r\nConnection: close\r\nContent-Length: "
                              + QByteArray::number(reply.size()) + "\r\n\r\n" + reply);
                socket->disconnectFromHost();
            });
        });
    }

    int answer(const QByteArray& what, const QJsonObject& body, QByteArray& reply)
    {
        if (what == "POST /v1/auth/sessions") {
            signedIn = body["identifier"].toString();
            reply = R"({"access_token":"a","refresh_token":"r","access_expires_at":"2099-01-01T00:00:00Z",)"
                    R"("refresh_expires_at":"2099-01-01T00:00:00Z","user":{"id":7,"username":"x"}})";
            return 200;
        }
        if (what == "PUT /v1/devices/" + kThisPc.toUtf8() + "/access-code") {
            code = body["access_code"].toString();
            return 200;
        }
        if (what == "POST /v1/me/devices") {
            ++answered;
            const bool mine = owner == signedIn;
            if (!mine && (code.isEmpty() || body["access_code"].toString() != code)) return ++refused, 403;
            if (!mine && !owner.isEmpty() && body["keep_owner"].toBool()) return ++refused, 409;
            if (!mine) ++added;
            owner = signedIn;
            return 200;
        }
        return what.startsWith("DELETE ") ? 200 : 404;
    }
};

// Never blocks on the next event: on a Mac there may be none.
static void runFor(int ms)
{
    QEventLoop loop;
    QTimer::singleShot(ms, &loop, &QEventLoop::quit);
    loop.exec();
}

static void waitFor(const std::function<bool()>& done)
{
    QElapsedTimer timer;
    timer.start();
    while (!done()) {
        VERIFY(timer.elapsed() < 10000);
        runFor(10);
    }
}

// The app, as MainController wires it.
struct App {
    ServerManager servers;
    HostManager host;
    AuthManager auth{&servers};
    CloudDeviceManager cloud{&servers, &auth, &host};

    explicit App(const Server& server)
    {
        servers.setServerUrl(QString("ws://127.0.0.1:%1").arg(server.tcp.serverPort()));
        auth.setHostManager(&host);
    }
    void signIn(const QString& name)
    {
        auth.login(name, "password");
        waitFor([this] { return auth.isLoggedIn(); });
    }
    void hostReady(const QString& code)
    {
        const QJsonObject message{{"type", "hostReady"}, {"deviceId", kThisPc},
                                  {"accessCode", code}, {"device_secret", "secret"}};
        VERIFY(QMetaObject::invokeMethod(&host, "onMessageReceived", Q_ARG(QJsonObject, message)));
        for (int i = 0; i < 3; ++i) cloud.syncAccessCode(kThisPc, code); // three signals in the app
    }
    // Every start and every reconnect does this.
    void bind(const Server& server)
    {
        const int before = server.answered;
        cloud.autoBindDevice(kThisPc);
        waitFor([&] { return server.answered > before; });
        runFor(200); // the app has read the answer
    }
};

int main(int argc, char** argv)
{
    QCoreApplication application(argc, argv);
    QCoreApplication::setApplicationName("own_device_test");
    QStandardPaths::setTestModeEnabled(true);
    auto& context = infra::ApplicationContext::instance();
    VERIFY(context.init());
    VERIFY(QDir(context.dbPath()).removeRecursively());
    VERIFY(QDir().mkpath(context.dbPath()));
    VERIFY(core::LocalConfigCenter::instance().init());

    Server server;
    auto app = std::make_unique<App>(server);
    app->signIn("owner");

    // Asked before the server has the code: waits instead of being refused.
    app->hostReady("111111");
    app->bind(server);
    VERIFY(server.owner == "owner" && server.added == 1 && server.refused == 0);

    // The next starts change nothing, also with a new code.
    app->hostReady("222222");
    app->bind(server);
    VERIFY(server.added == 1 && server.refused == 0);

    // Deleted from the list: stays away until the next sign-in.
    server.owner.clear();
    app->bind(server);
    VERIFY(server.owner.isEmpty());
    app = std::make_unique<App>(server);
    app->signIn("owner");
    app->hostReady("222222");
    waitFor([&] { return server.code == "222222"; });
    app->bind(server);
    VERIFY(server.owner.isEmpty() && server.added == 1);
    app->auth.logout();
    waitFor([&] { return !app->auth.isLoggedIn(); });
    app->signIn("owner");
    app->bind(server);
    VERIFY(server.owner == "owner" && server.added == 2);

    // Someone else signs in on it: it stays with the account that has it.
    app->auth.logout();
    waitFor([&] { return !app->auth.isLoggedIn(); });
    app->signIn("colleague");
    app->bind(server);
    VERIFY(server.owner == "owner" && server.added == 2);
    // Free again: the next start adds it to the account signed in.
    server.owner.clear();
    app->bind(server);
    VERIFY(server.owner == "colleague" && server.added == 3);
    return 0;
}
