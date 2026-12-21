# Sourced by the app and screenshot builds. Keep SwiftPM output outside the checkout.
ui_args=(--package-path DotUI --scratch-path "$work/dot-ui" --configuration release)
swift build "${ui_args[@]}" --product DotUI
ui_bin=$(swift build "${ui_args[@]}" --show-bin-path)
ui_flags=(-I "$ui_bin" -I "$ui_bin/Modules" -L "$ui_bin" -lDotUI)
