import SwiftUI
import UIKit
import SaveCore

struct HomeView: View {
    @ObservedObject var model: AppModel
    @State private var showDiagnostics = false
    @State private var showReport = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .trailing, spacing: 16) {
                    header
                    linkCard
                    actionRow
                    if model.busy || model.headline.isEmpty == false {
                        statusCard
                    }
                    if model.report.isEmpty == false {
                        reportCard
                    }
                    if model.engineReport.isEmpty == false {
                        engineCard
                    }
                    footer
                }
                .padding(16)
            }
            .navigationBarTitle("حفظ في الصور", displayMode: .inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("التشخيص") { showDiagnostics = true }
                }
            }
            .sheet(isPresented: $showDiagnostics) {
                DiagnosticsView(model: model)
                    .environment(\.layoutDirection, .rightToLeft)
            }
        }
        .navigationViewStyle(.stack)
    }

    private var header: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Text("SaveToPhotos")
                .font(.largeTitle.bold())
            Text("الصق لينك هنا، أو ابعت لينك من الشير شيت وافتح التطبيق — الاتنين بيوصلوا لنفس المحرك.")
                .font(.subheadline)
                .foregroundColor(.secondary)
            Text("الإصدار \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var linkCard: some View {
        VStack(alignment: .trailing, spacing: 8) {
            Text("اللينك")
                .font(.headline)
            TextField("https://", text: $model.linkText)
                .textFieldStyle(RoundedBorderTextFieldStyle())
                .keyboardType(.URL)
                .autocapitalization(.none)
                .disableAutocorrection(true)
                .environment(\.layoutDirection, .leftToRight)
            if model.clipboardHasText {
                Button(action: { model.pasteFromClipboard() }) {
                    Text("فيه لينك في الحافظة — الصقه")
                        .font(.footnote)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 12)
                        .background(Color.accentColor.opacity(0.15))
                        .cornerRadius(8)
                }
                Text("لصق اللينك بيفتح تنبيه من iOS (Allow Paste) لأن ده اللي بيخلي الإضافة توصلك.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            if model.clipboardNote.isEmpty == false {
                Text(model.clipboardNote).font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private var actionRow: some View {
        VStack(spacing: 10) {
            Button(action: { model.saveTyped() }) {
                Text(model.busy ? "شغال…" : "نزّل واحفظ")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(model.busy ? Color.gray : Color.accentColor)
                    .foregroundColor(.white)
                    .cornerRadius(12)
            }
            .disabled(model.busy)

            HStack(spacing: 10) {
                Button(action: { model.runSelfTest() }) {
                    Text("اختبر الحفظ")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.secondary.opacity(0.15))
                        .cornerRadius(10)
                }
                .disabled(model.busy)

                Button(action: {
                    if model.permission == .notDetermined {
                        Task { await model.requestPermission() }
                    } else if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url, options: [:], completionHandler: nil)
                    }
                }) {
                    Text(model.permission == .notDetermined ? "اسمح بالصور" : "إعدادات الصور")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.secondary.opacity(0.15))
                        .cornerRadius(10)
                }
            }
            .buttonStyle(BorderlessButtonStyle())

            Button(action: { model.runEngineTest() }) {
                Text("اختبر المحرك (بايثون + yt-dlp)")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.secondary.opacity(0.15))
                    .cornerRadius(10)
            }
            .disabled(model.busy)
        }
    }

    private var statusCard: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if model.progress.isEmpty == false {
                Text(model.progress).font(.footnote).foregroundColor(.secondary)
            }
            if model.headline.isEmpty == false {
                Text(model.headline).font(.body)
            }
            Text("صلاحية الصور: \(model.permission.arabic)")
                .font(.caption)
                .foregroundColor(model.permission.canAdd ? .secondary : .red)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(12)
        .background(Color.secondary.opacity(0.08))
        .cornerRadius(12)
    }

    private var reportCard: some View {
        VStack(alignment: .trailing, spacing: 8) {
            Text("آخر تقرير").font(.headline)
            ScrollView {
                Text(model.report)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, .leftToRight)
            }
            .frame(maxHeight: 220)
            Button(action: {
                Pasteboard.copy(model.report)
            }) {
                Text("انسخ التقرير").font(.footnote)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.08))
        .cornerRadius(12)
    }

    private var engineCard: some View {
        VStack(alignment: .trailing, spacing: 8) {
            Text("تقرير المحرك").font(.headline)
            ScrollView {
                Text(model.engineReport)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, .leftToRight)
            }
            .frame(maxHeight: 180)
        }
        .padding(12)
        .background(Color.secondary.opacity(0.08))
        .cornerRadius(12)
    }

    private var footer: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if model.lastSummary.isEmpty == false {
                Text(model.lastSummary).font(.caption).foregroundColor(.secondary)
            }
            if model.hasExtension == false {
                Text("الإضافة (الشير شيت) مش موجودة جوه النسخة دي — استخدم خانة اللينك فوق، وهي نفس المحرك.")
                    .font(.caption2)
                    .foregroundColor(.red)
                    .multilineTextAlignment(.trailing)
            }
            if model.pythonChecked, PythonRuntime.shared.status.isReady == false {
                Text("محرك بايثون مش شغال: \(PythonRuntime.shared.status.arabic). التطبيق شغال بالمسار الاحتياطي بس، وده أضعف.")
                    .font(.caption2)
                    .foregroundColor(.orange)
                    .multilineTextAlignment(.trailing)
            }
            Text("سناب شات مفيهاش طريقة تنزيل شغالة، وده مش هيشتغل هنا.")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
