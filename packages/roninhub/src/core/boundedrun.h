#pragma once
#include <QByteArray>
#include <QString>
#include <QStringList>

// Runs a program for at most timeoutMs and reads at most maxBytes of its output (what came before the
// cap is returned). A program that runs longer or writes more is stopped, and *exitCode is -1;
// otherwise it is the program's own. maxBytes < 0: the output isn't read, only the time counts.
QByteArray boundedRun(const QString &program, const QStringList &args, int timeoutMs, qint64 maxBytes, int *exitCode = nullptr,
                      bool merged = false);
// first | second, the same way: both are stopped when either limit is passed.
QByteArray boundedPipe(const QString &first, const QStringList &firstArgs, const QString &second, const QStringList &secondArgs,
                       int timeoutMs, qint64 maxBytes, int *exitCode = nullptr);
