import Foundation

extension Error {
    /// What a log may say about an error: its domain and code (`NSCocoaErrorDomain 513`). Never its description,
    /// which names the file or folder it was about ("“Holiday.jpg” couldn't be copied"), and logs are kept and read by
    /// more than the user.
    public var logCode: String {
        let error = self as NSError
        return "\(error.domain) \(error.code)"
    }
}
