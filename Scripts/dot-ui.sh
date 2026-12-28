# Sourced by the app and screenshot builds. Keep SwiftPM output outside the checkout.
# SwiftPM can embed absolute source paths in the static library. Build from
# the same temporary workspace as the rest of the app, even for local tests.
mkdir "$work/DotUI"
cp -R DotUI/{Package.swift,Sources,Tests} "$work/DotUI/"
ui_args=(--package-path "$work/DotUI" --scratch-path "$work/dot-ui" --configuration release)
swift build "${ui_args[@]}" --product DotUI
ui_bin=$(swift build "${ui_args[@]}" --show-bin-path)
ui_flags=(-I "$ui_bin" -I "$ui_bin/Modules" -L "$ui_bin" -lDotUI)
