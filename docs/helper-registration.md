# Helper Registration Notes

The DHCP helper must run with privileges because it binds UDP port 67. The app uses `SMAppService.daemon(plistName:)` on macOS 13+.

Internal build requirements:

- Build the app and helper with the same developer identity or internal signing identity.
- A privileged package must not use ad-hoc signing (`CODE_SIGN_IDENTITY=-`) or `SKIP_CODESIGN=1`; the package script fails before building unless the isolated-development-only `ALLOW_INSECURE_PRIVILEGED_ADHOC_SIGNING=1` override is explicit.
- The helper rejects every XPC connection when its own signature has no Team Identifier, unless a custom deployment supplies an explicit `DHCP_HELPER_CLIENT_REQUIREMENT`.
- Bundle `com.dhcp-tool.helper.plist` inside the app under `Contents/Library/LaunchDaemons/`.
- Bundle the `DHCPHelper` executable inside `Contents/MacOS/`.
- Use `BundleProgram` in the daemon plist so ServiceManagement resolves the helper executable inside the app bundle.
- The daemon label and Mach service name must both be `com.dhcp-tool.helper`.
- On first registration, macOS may require approval in System Settings.

Validation commands:

```bash
plutil -lint Resources/LaunchDaemons/com.dhcp-tool.helper.plist
swift build --product DHCPToolApp
swift build --product DHCPHelper
```
