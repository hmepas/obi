import Foundation
import ObiWMCore

extension Config {
    static func load(path: String?, log: Log?) -> Config {
        load(
            path: path,
            onInfo: { log?.info($0) },
            onError: { log?.error($0) }
        )
    }
}
