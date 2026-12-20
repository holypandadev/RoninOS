#pragma once
#include <QString>
#include <QStringList>
#include <functional>

// Runs a program and waits for it; tests swap in a fake that records the calls.
struct ICommands {
    virtual ~ICommands() = default;
    // Exit code (-1: could not start or timed out). `out` gets the standard output.
    virtual int run(const QString &program, const QStringList &args, QString *out = nullptr) = 0;
    // Starts it without waiting: `done`, if given, gets the exit code later (-1: could not start or timed out).
    virtual void start(const QString &program, const QStringList &args, std::function<void(int)> done = {})
    {
        const int code = run(program, args);
        if (done)
            done(code);
    }
};

struct ProcessCommands : ICommands {
    int run(const QString &program, const QStringList &args, QString *out = nullptr) override;
    void start(const QString &program, const QStringList &args, std::function<void(int)> done = {}) override;
};
