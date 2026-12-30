# Both local desktops use the same app target and the reviewed Hub source list.
compile_desktop() {
  local app="$1"
  shift
  # SwiftUI.VideoPlayer needs the AVPlayerView superclass at runtime, even without direct AppKit references.
  xcrun swiftc "$@" -framework AVKit -framework Photos -framework PhotosUI -parse-as-library Mac/Shared/*.swift Mac/App/*.swift "${hub_sources[@]}" Mac/Insights/*.swift Mac/Access/*.swift Link/*.swift Cloud/*.swift AppleSync/*.swift Widgets/WidgetBridge.swift -o "$app/Contents/MacOS/PersonOS"
}
