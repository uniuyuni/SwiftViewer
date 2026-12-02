import SwiftUI

enum ToolbarDisplayMode: String {
    case systemDefault, iconAndText, iconOnly
}

public struct SettingsView: View {
    public init() {}
    
    private enum Tabs: Hashable {
        case general, appearance
    }
    
    public var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem {
                    Label("General", systemImage: "gear")
                }
                .tag(Tabs.general)
            
            AppearanceSettingsView()
                .tabItem {
                    Label("Appearance", systemImage: "paintpalette")
                }
                .tag(Tabs.appearance)
        }
        .padding(20)
        .frame(width: 435, height: 230)
    }
}

struct GeneralSettingsView: View {
    @AppStorage("defaultAppMode") private var defaultAppMode: String = "folders"
    
    var body: some View {
        Form {
            Picker("Start in:", selection: $defaultAppMode) {
                Text("Folders").tag("folders")
                Text("Catalogs").tag("catalogs")
            }
            
            Section("Maintenance") {
                Button("Clear Thumbnail Cache") {
                    ThumbnailCacheService.shared.clearCache()
                    ImageCacheService.shared.clearCache()
                }
            }
        }
        .padding()
    }
}

struct AppearanceSettingsView: View {
    @AppStorage("defaultThumbnailSize") private var defaultThumbnailSize: Double = 100.0
    @AppStorage("previewImageSize") private var previewImageSize: Int = 1024
    @AppStorage("filesOnlyWithSidebar") private var filesOnlyWithSidebar = false
    @AppStorage("animatesSidebarToggle") private var animatesSidebarToggle = true
    @AppStorage("toolbarDisplayMode") private var toolbarDisplayMode = ToolbarDisplayMode.systemDefault
    @AppStorage(FullImageLoadDelay.key) private var fullImageLoadDelay = FullImageLoadDelay.defaultValue
    
    var body: some View {
        Form {
            Toggle("左ペイン表示中はファイル一覧のみ", isOn: $filesOnlyWithSidebar)
            Toggle("左ペインの開閉をアニメーションする", isOn: $animatesSidebarToggle)

            Picker("ツールバーの表示", selection: $toolbarDisplayMode) {
                Text("システム既定").tag(ToolbarDisplayMode.systemDefault)
                Text("アイコンと文字").tag(ToolbarDisplayMode.iconAndText)
                Text("アイコンのみ").tag(ToolbarDisplayMode.iconOnly)
            }

            Slider(value: $defaultThumbnailSize, in: 50...300) {
                Text("Default Thumbnail Size")
            } minimumValueLabel: {
                Text("Small")
            } maximumValueLabel: {
                Text("Large")
            }
            
            Picker("Offline Preview Size", selection: $previewImageSize) {
                Text("1024px").tag(1024)
                Text("1600px").tag(1600)
                Text("2048px").tag(2048)
                Text("3840px (4K)").tag(3840)
            }

            Picker("全画素を裏で読み始めるまで", selection: $fullImageLoadDelay) {
                ForEach(FullImageLoadDelay.choices, id: \.self) { value in
                    Text(FullImageLoadDelay.label(value)).tag(value)
                }
            }
            .help("プレビューを画面に収めて見ているとき、拡大に備えて全画素の画像を読み始めるまでの時間。短いほど拡大がすぐ鮮明になり、長いほど画像を次々送るときのメモリと処理が減ります。")
        }
        .padding()
    }
}
