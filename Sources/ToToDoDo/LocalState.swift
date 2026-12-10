import SwiftUI

/// In the macOS 27 SDK `@State` is a macro whose plugin (SwiftUIMacros) ships only
/// with Xcode. Using the property wrapper type through an alias skips the macro,
/// so the app builds with the Command Line Tools alone. Use `@LocalState` instead
/// of `@State` everywhere in this target.
typealias LocalState = SwiftUI.State
