import Foundation
import ObiWMCore

/// Services handed to every widget. Rebuilt wholesale on reload / theme change.
final class Context {
    let config: Config
    let theme: Theme
    let wm: WMStore
    let scheduler: Scheduler
    let shell: Shell
    let log: Log

    init(config: Config, theme: Theme, wm: WMStore, scheduler: Scheduler, shell: Shell, log: Log) {
        self.config = config
        self.theme = theme
        self.wm = wm
        self.scheduler = scheduler
        self.shell = shell
        self.log = log
    }
}
