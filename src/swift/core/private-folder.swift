import Foundation

/// ~/.pixelzen holds what the user says (zen.log logs each request), every conversation (threads), what Zen remembers
/// and the license. macOS puts every account in the `staff` group and leaves home folders open to it, and a folder
/// made with the default mode is readable by all, so this one is closed to everyone but its user (0700), also when
/// an older build made it open.
enum PrivateFolder {
	/// Makes the folder if it's missing and closes it to other accounts. Whether it's private now.
	@discardableResult
	static func prepare(_ url: URL = Constants.zenDirectory) -> Bool {
		let manager = FileManager.default
		try? manager.createDirectory(
			at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
		// chmod follows a symlinked folder to the real one.
		guard chmod(url.path, 0o700) == 0 else {
			Log.info(message: "data folder: couldn't make \(url.path) private (errno \(errno))")
			return false
		}
		return true
	}
}
