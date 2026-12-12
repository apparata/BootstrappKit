//
//  Copyright © 2019 Apparata AB. All rights reserved.
//

import Foundation

/// Writes `xcshareddata/IDETemplateMacros.plist` into an `.xcodeproj` so that
/// new files created in Xcode get the template's copyright header.
internal enum XcodeProjectHeaderTemplate {

    static func write(under xcodeProjectPath: Path, context: Context, overwrite: Bool = true) throws {
        let sharedDataPath = xcodeProjectPath.appendingComponent("xcshareddata")
        let templatePath = sharedDataPath.appendingComponent("IDETemplateMacros.plist")

        if !overwrite, templatePath.exists {
            return
        }

        if !sharedDataPath.exists {
            try sharedDataPath.createDirectory(withIntermediateDirectories: true, attributes: nil)
        }

        let year: String = context["CURRENT_YEAR"] as? String ?? "YEAR"
        let copyrightHolder: String = context["COPYRIGHT_HOLDER"] as? String ?? "COPYRIGHT_HOLDER"
        let template = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>FILEHEADER</key>
            <string>
        //  Copyright © \(year) \(copyrightHolder). All rights reserved.
        //</string>
        </dict>
        </plist>
        """
        try template.write(to: templatePath.url, atomically: true, encoding: .utf8)
    }
}
