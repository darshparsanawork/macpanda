import Foundation

// An app extension's executable starts in Foundation's NSExtensionMain, which loads the
// principal class named in Info.plist (MacPandaFinderSync) when Finder asks for it.
@_silgen_name("NSExtensionMain")
func NSExtensionMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

exit(NSExtensionMain(CommandLine.argc, CommandLine.unsafeArgv))
