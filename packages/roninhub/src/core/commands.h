#pragma once
#include <QString>
#include <QStringList>

// Runs a program and waits for it; tests swap in a fake that records the calls.
struct ICommands {
    virtual ~ICommands() = default;
    // Exit code (-1: could not start or timed out). `out` gets the standard output.
    virtual int run(const QString &program, const QStringList &args, QString *out = nullptr) = 0;
};

struct ProcessCommands : ICommands {
    int run(const QString &program, const QStringList &args, QString *out = nullptr) override;
};
