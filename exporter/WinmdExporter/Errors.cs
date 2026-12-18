// SPDX-License-Identifier: ISC
namespace WinmdExporter;

/// <summary>Any deterministic, contextual failure of the exporter. Never caught and continued.</summary>
internal sealed class ExporterException : Exception
{
    public ExporterException(string message) : base(message) { }
    public ExporterException(string message, Exception inner) : base(message, inner) { }
}
