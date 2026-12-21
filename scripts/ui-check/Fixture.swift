import SwiftUI
import AppKit

struct Fixture: View {
    let name: String
    var body: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading) {
                Text("Ready").accessibilityIdentifier("ready")
                switch name {
                case "11pt": Text("Small").font(.system(size: 11))
                case "12pt": Text("Normal").font(.system(size: 12))
                case "11.5pt": Text("Small").font(.system(size: 11.5))
                case "caption":
                    Text("Caption").font(.caption)
                    Text("Footnote").font(.footnote)
                case "child run":
                    Text("\(Text("Bigger ").font(.system(size: 14)))\(Text("small").font(.system(size: 11)))")
                case "offscreen":
                    ScrollView {
                        Color.clear.frame(height: 900)
                        Text("Small").font(.system(size: 11))
                    }.frame(height: 100)
                case "icon": Image(systemName: "star").font(.system(size: 10))
                case "identical siblings":
                    HStack {
                        Text("Same").font(.system(size: 11))
                        Text("Same").font(.system(size: 11))
                    }
                case "row overflow":
                    Color.clear.frame(height: 20).overlay(alignment: .leading) {
                        HStack {
                            Text("Wide content").frame(width: 700, alignment: .leading)
                                .background(.blue.opacity(0.1)).accessibilityIdentifier("wide")
                        }.fixedSize()
                    }
                case "vertical overflow":
                    Color.clear.frame(height: 20).overlay(alignment: .topLeading) {
                        Rectangle().fill(.blue.opacity(0.1)).frame(width: 100, height: 900)
                            .accessibilityLabel("Tall content").accessibilityIdentifier("tall")
                    }
                case "scroll area":
                    ScrollView(.horizontal) {
                        Text("Scrollable content").frame(width: 700, alignment: .leading)
                            .background(.blue.opacity(0.1)).accessibilityIdentifier("scrollwide")
                    }.frame(height: 30)
                case "candidates only":
                    HStack(alignment: .top) {
                        Text("Card one").frame(width: 100, height: 40).background(.blue.opacity(0.2))
                        Text("Card two").frame(width: 100, height: 40).background(.blue.opacity(0.2)).offset(y: 2)
                    }.accessibilityElement(children: .contain)
                    ZStack {
                        Button("Covered") {}
                        Rectangle().fill(.red).frame(width: 100, height: 30).accessibilityLabel("Overlay")
                    }
                default: EmptyView()
                }
            }.padding().frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 480, height: 560),
                      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
let hosting = NSHostingView(rootView: Fixture(name: CommandLine.arguments[1]))
hosting.sizingOptions = []
window.contentView = hosting
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
app.run()
