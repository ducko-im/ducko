import Foundation

/// Prompts and guidance meant for the person at the terminal go to standard error, so stdout carries only formatted
/// command and event output. A write that fails, as on a terminal that has hung up, is dropped instead of ending the
/// process.
func printToStandardError(_ message: String, terminator: String = "\n") {
    try? FileHandle.standardError.write(contentsOf: Data((message + terminator).utf8))
}

/// Prints `line`, which `formatter` made, on standard error, so a script's output stays what the command sent. In JSON it
/// is a record like any other and goes to standard output.
func printWarning(_ line: String, formatter: any CLIFormatter) {
    if formatter is JSONFormatter { print(line) } else { printToStandardError(line) }
}
