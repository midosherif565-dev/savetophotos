import SwiftUI
import UIKit
import SaveCore

struct DiagnosticsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.presentationMode) private var presentationMode
    @State private var copied = false
    @State private var clipboardProbe = ""
    @State private var pythonProbe = ""

    private var extensions: [ExtensionInfo] { BundleInspector.embeddedExtensions() }
    private var appProfile: ProvisioningProfile? { BundleInspector.appProfile() }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .trailing, spacing: 14) {
                    Text("الصورة دي فيها Team ID بتاع توقيعك وآخر لينك جرّبته. ابعتها لينا بس، ومتنشرهاش.")
                        .font(.caption)
                        .foregroundColor(.orange)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: .infinity, alignment: .trailing)

                    section("التطبيق") {
                        row("معرّف التطبيق", Bundle.main.bundleIdentifier ?? "?")
                        row("الإصدار", "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
                        row("نظام التشغيل", UIDevice.current.systemVersion)
                        row("الموديل (hardware)", EnvironmentProbe.machine())
                    }

                    section("الإضافة (Share Extension)") {
                        if extensions.isEmpty {
                            row("الحالة", "مش موجودة في الحزمة — التوقيع شالها")
                        } else {
                            ForEach(extensions.indices, id: \.self) { index in
                                let item = extensions[index]
                                row("الحالة", "موجودة في الحزمة (ده مش دليل إن الشير شيت بيظهر)")
                                row("الاسم", item.name)
                                row("المعرّف", item.bundleIdentifier)
                                row("الإصدار", item.version)
                                row("بروفايلها", item.profile == nil ? "ملف embedded.mobileprovision مش موجود جوه الحزمة" : item.profile!.name)
                            }
                        }
                        Button(action: { clipboardProbe = Pasteboard.string() ?? "الحافظة فاضية" }) {
                            Text("اقرأ آخر أثر من الإضافة (من الحافظة)").font(.footnote)
                        }
                        if clipboardProbe.isEmpty == false {
                            row("آخر أثر", clipboardProbe)
                        }
                        Text("قراءة الحافظة بتطلع تنبيه من النظام (Allow Paste).")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }

                    section("صلاحية الصور") {
                        row("Add-only", PhotoLibraryBridge.addOnlyStatus().arabic)
                        row("Read/write", PhotoLibraryBridge.readWriteStatus().arabic)
                        row("التحقق من الحفظ", PhotoLibraryBridge.readWriteStatus() == .authorized
                            ? "ممكن (التطبيق بيقرأ المكتبة)"
                            : "مش ممكن بصلاحية الإضافة فقط — التطبيق مش بيقرأ المكتبة")
                    }

                    section("App Group") {
                        row("containerURL", FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: EnvironmentProbe.appGroupID) == nil ? "nil" : "موجود")
                        row("الجروبات في التوقيع", appProfile.map { $0.appGroups.isEmpty ? "مفيش ولا جروب" : $0.appGroups.joined(separator: ", ") } ?? "مفيش بروفايل")
                        row("ملاحظة", "التطبيق مش بيعتمد على App Group في أي حاجة")
                    }

                    section("التوقيع") {
                        row("اسم البروفايل", appProfile?.name ?? "ملف embedded.mobileprovision مش موجود (Sideloadly بيحطّه وقت التسطيب)")
                        row("application-identifier", appProfile?.applicationIdentifier ?? "مفيش")
                        row("Team", appProfile?.teamIdentifier ?? "مفيش")
                        row("ينتهي", appProfile?.expirationText ?? "غير معروف")
                        row("get-task-allow", appProfile.map { $0.getTaskAllow == true ? "موجود" : "مش موجود" } ?? "?")
                    }

                    section("محرك التنزيل") {
                        row("بايثون", PythonRuntime.shared.status.arabic)
                        row("stdlib", PythonRuntime.shared.stdlibPath ?? "ناقص")
                        row("lib-dynload", PythonRuntime.shared.libDynloadPath ?? "ناقص")
                        row("فحص فعلي", pythonProbe.isEmpty ? "بيفحص…" : pythonProbe)
                    }

                    section("آخر محاولة") {
                        if let record = RunStore.load() {
                            row("النتيجة", record.ok ? "نجحت" : "فشلت")
                            row("الملخص", record.summary)
                            row("اللينك", record.link)
                            if let error = record.events.first(where: { $0.isError }) {
                                row("أول خطأ", "\(error.stage): \(error.detail)")
                            }
                        } else {
                            row("الحالة", "مفيش محاولة متسجلة")
                        }
                    }

                    Button(action: {
                        RunStore.clear()
                        model.report = ""
                        model.lastSummary = ""
                    }) {
                        Text("امسح سجل آخر محاولة")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.secondary.opacity(0.15))
                            .cornerRadius(12)
                    }

                    Button(action: copyEverything) {
                        Text(copied ? "اتنسخ" : "انسخ كل التشخيص")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.accentColor)
                            .foregroundColor(.white)
                            .cornerRadius(12)
                    }

                    Button(action: openSettings) {
                        Text("افتح إعدادات التطبيق")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.secondary.opacity(0.15))
                            .cornerRadius(12)
                    }
                }
                .padding(16)
            }
            .navigationBarTitle("التشخيص", displayMode: .inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("تم") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .task { pythonProbe = await PythonRuntime.shared.probe() }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            Text(title).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(12)
        .background(Color.secondary.opacity(0.08))
        .cornerRadius(12)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label).font(.caption).foregroundColor(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.caption)
                .multilineTextAlignment(.leading)
                .environment(\.layoutDirection, .leftToRight)
        }
    }

    private func copyEverything() {
        var text = "SaveToPhotos diagnostics\n"
        text += EnvironmentProbe.summary().sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
        text += "\nphotos addOnly: \(PhotoLibraryBridge.addOnlyStatus().rawValue)\n"
        text += "photos readWrite: \(PhotoLibraryBridge.readWriteStatus().rawValue)\n"
        text += "python: \(PythonRuntime.shared.status.english)\n"
        for item in extensions {
            text += "extension: \(item.name) \(item.bundleIdentifier) v\(item.version)\n"
            if let profile = item.profile {
                text += "  profile \(profile.name) appid \(profile.applicationIdentifier ?? "?") groups \(profile.appGroups.joined(separator: ",")) expires \(profile.expirationText)\n"
            } else {
                text += "  no embedded profile\n"
            }
        }
        if let profile = appProfile {
            text += "app profile \(profile.name) appid \(profile.applicationIdentifier ?? "?") groups \(profile.appGroups.joined(separator: ",")) get-task-allow \(profile.getTaskAllow == true) expires \(profile.expirationText)\n"
        } else {
            text += "app: no embedded profile\n"
        }
        if let record = RunStore.load() { text += "\n" + RunStore.format(record) }
        Pasteboard.copy(text)
        copied = true
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }
}
