import SwiftUI
import UIKit
import AVFoundation
import PhotosUI

struct Photo: Identifiable {
    enum Stage { case reading, translating, done, empty, failed }
    let id = UUID()
    let image: UIImage
    var blocks = [PhotoBlock]()
    var stage = Stage.reading

    /// Upright copy, small enough for text recognition and memory.
    init(_ original: UIImage) {
        let side = max(original.size.width,original.size.height) * original.scale
        let ratio = min(1,2600/max(1,side)) * original.scale
        let size = CGSize(width:max(1,(original.size.width*ratio).rounded()),height:max(1,(original.size.height*ratio).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        image = UIGraphicsImageRenderer(size:size,format:format).image { _ in original.draw(in:CGRect(origin:.zero,size:size)) }
    }
}

struct PhotoScreen: View {
    @ObservedObject var studio: Studio
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        // A ZStack, because a Group would run onDisappear when the camera is replaced by the photo.
        ZStack {
            if let photo = studio.photo {
                PhotoResult(studio:studio, photo:photo, onClose:close)
            } else {
                CameraScreen(onClose:close) { studio.read($0) }
            }
        }
        .onDisappear { studio.closePhoto() }
    }
    private func close() { studio.closePhoto(); dismiss() }
}

// MARK: - Result

private struct PhotoResult: View {
    @ObservedObject var studio: Studio
    let photo: Photo
    let onClose: () -> Void

    @State private var original = false
    @State private var selected: UUID?
    @State private var copied = false
    @State private var scale: CGFloat = 1
    @State private var offset = CGSize.zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag = CGSize.zero

    private var allText: String {
        photo.blocks.map { $0.target.isEmpty ? $0.source : $0.target }.joined(separator:"\n")
    }

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:8) {
                icon("xmark","Kapat",action:onClose)
                Spacer()
                if !photo.blocks.isEmpty {
                    icon(original ? "character.bubble" : "photo", original ? "Çeviriyi göster" : "Özgün fotoğraf") { original.toggle() }
                    icon(copied ? "checkmark" : "doc.on.doc","Tümünü kopyala") {
                        UIPasteboard.general.string = allText
                        copied = true
                        Task { try? await Task.sleep(nanoseconds:1_400_000_000); copied = false }
                    }
                }
                icon("camera","Yeni fotoğraf") { studio.closePhoto() }
            }
            .padding(.horizontal,16).padding(.vertical,10)

            GeometryReader { geo in
                picture(geo.size)
                    .scaleEffect(scale * pinch)
                    .offset(x:offset.width + drag.width,y:offset.height + drag.height)
                    .frame(width:geo.size.width,height:geo.size.height)
                    .contentShape(Rectangle())
                    .gesture(MagnifyGesture().updating($pinch) { v,s,_ in s = v.magnification }
                        .onEnded { v in
                            scale = min(6,max(1,scale * v.magnification))
                            if scale == 1 { offset = .zero }
                        })
                    .simultaneousGesture(DragGesture().updating($drag) { v,s,_ in if scale > 1 { s = v.translation } }
                        .onEnded { v in
                            guard scale > 1 else { return }
                            offset.width += v.translation.width; offset.height += v.translation.height
                        })
                    .onTapGesture(count:2) { withAnimation(.easeOut(duration:0.2)) { scale = scale > 1 ? 1 : 2.5; offset = .zero } }
            }
            .clipped()
            .background(Theme.creamDeep)

            results.frame(maxHeight:.infinity)
        }
        .background(Theme.cream.ignoresSafeArea())
    }

    private func picture(_ room: CGSize) -> some View {
        let size = photo.image.size
        let fit = min(room.width/size.width,room.height/size.height)
        let w = size.width*fit, h = size.height*fit
        return ZStack(alignment:.topLeading) {
            Image(uiImage:photo.image).resizable().frame(width:w,height:h)
            if !original {
                ForEach(photo.blocks) { block in
                    if !block.target.isEmpty {
                        let box = block.box
                        let line: CGFloat = box.height*h/CGFloat(block.lines)
                        let width: CGFloat = box.width*w+4, height: CGFloat = box.height*h+2
                        let x: CGFloat = box.minX*w-2, y: CGFloat = box.minY*h-1
                        Text(block.target)
                            .font(.system(size:max(5,line*0.78),weight:.medium))
                            .minimumScaleFactor(0.25)
                            .lineLimit(block.lines + 1)
                            .foregroundStyle(Theme.navy)
                            .padding(.horizontal,1)
                            .frame(width:width,height:height,alignment:.leading)
                            .background(selected == block.id ? Theme.pastelSage : Theme.surface.opacity(0.95),in:RoundedRectangle(cornerRadius:2))
                            .offset(x:x,y:y)
                            .onTapGesture { Haptic.play(.selection); selected = block.id }
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .frame(width:w,height:h)
    }

    @ViewBuilder private var results: some View {
        switch photo.stage {
        case .reading:
            HStack(spacing:10) { ProgressView(); Text("Yazı okunuyor") }.foregroundStyle(Theme.navyMuted)
        case .empty:
            Text("Yazı bulunamadı").foregroundStyle(Theme.navyMuted)
        default:
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:0) {
                        if photo.stage == .failed {
                            HStack {
                                Text("Çeviri tamamlanamadı").foregroundStyle(Theme.crimson)
                                Spacer()
                                Button("Tekrar") { studio.read(photo.image) }.buttonStyle(TapStyle()).foregroundStyle(Theme.crimson)
                            }.padding(.vertical,12)
                        }
                        ForEach(photo.blocks) { row($0).id($0.id) }
                    }.padding(.horizontal,18).padding(.bottom,20)
                }
                .onChange(of:selected) { _,value in
                    guard let id = value else { return }
                    withAnimation(.easeOut(duration:0.2)) { proxy.scrollTo(id,anchor:.center) }
                }
            }
        }
    }

    private func row(_ block: PhotoBlock) -> some View {
        VStack(alignment:.leading,spacing:4) {
            if !block.fixed {
                Text(block.source).font(Theme.body(14,relativeTo:.footnote)).foregroundStyle(Theme.navyMuted)
            }
            if block.fixed {
                Text(block.source).font(Theme.body(18)).foregroundStyle(Theme.navy)
            } else if block.failed {
                Text("Çevrilemedi").font(Theme.body(15)).foregroundStyle(Theme.crimson)
            } else if block.target.isEmpty {
                if photo.stage == .translating { ProgressView().controlSize(.mini) }
            } else {
                Text(block.target).font(Theme.body(19)).foregroundStyle(Theme.navy)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth:.infinity,alignment:.leading)
        .padding(.vertical,11).padding(.horizontal,8)
        .background(selected == block.id ? Theme.pastelSage : .clear,in:RoundedRectangle(cornerRadius:10))
        .overlay(alignment:.bottom) { Rectangle().fill(Theme.hairline).frame(height:1) }
    }

    private func icon(_ name: String,_ label: String,action: @escaping () -> Void) -> some View {
        Button(action:action) {
            Image(systemName:name).font(.system(size:15,weight:.medium)).foregroundStyle(Theme.navy)
                .frame(width:38,height:38).background(Theme.surface,in:Circle())
                .overlay(Circle().stroke(Theme.hairline,lineWidth:1)).contentShape(Circle())
        }.buttonStyle(TapStyle()).accessibilityLabel(label)
    }
}

// MARK: - Camera

private struct CameraScreen: View {
    let onClose: () -> Void
    let onImage: (UIImage) -> Void

    @StateObject private var camera = Camera()
    @State private var picked: PhotosPickerItem?
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if camera.state == .ready { CameraPreview(session:camera.session).ignoresSafeArea() }
            if camera.state == .denied {
                VStack(spacing:14) {
                    Text("Kamera izni kapalı")
                    Button("iOS Ayarları") {
                        if let url = URL(string:UIApplication.openSettingsURLString) { openURL(url) }
                    }.buttonStyle(TapStyle()).padding(.horizontal,16).padding(.vertical,9).background(.white.opacity(0.18),in:Capsule())
                }.foregroundStyle(.white)
            } else if camera.state == .missing {
                Text("Kamera kullanılamıyor").foregroundStyle(.white)
            }
            VStack {
                HStack {
                    round("xmark","Kapat",action:onClose)
                    Spacer()
                    if camera.hasTorch { round(camera.torch ? "bolt.fill" : "bolt.slash","Işık") { camera.toggleTorch() } }
                }
                Spacer()
                HStack {
                    PhotosPicker(selection:$picked,matching:.images) { face("photo.on.rectangle") }
                        .accessibilityLabel("Galeriden seç")
                    Spacer()
                    Button {
                        camera.shoot()
                    } label: {
                        Circle().fill(.white).frame(width:66,height:66)
                            .padding(5).overlay(Circle().stroke(.white,lineWidth:3))
                    }
                    .buttonStyle(TapStyle()).disabled(camera.state != .ready || camera.shooting)
                    .opacity(camera.state == .ready && !camera.shooting ? 1 : 0.35)
                    .accessibilityLabel("Fotoğraf çek")
                    Spacer()
                    Color.clear.frame(width:46,height:46)
                }
            }.padding(.horizontal,22).padding(.vertical,16)
        }
        .onAppear { camera.taken = onImage; camera.start() }
        .onDisappear { camera.stop() }
        .onChange(of:picked) { _,item in
            guard let item else { return }
            Haptic.play(.light)
            Task {
                if let data = try? await item.loadTransferable(type:Data.self), let image = UIImage(data:data) { onImage(image) }
                picked = nil
            }
        }
    }
    private func face(_ name: String) -> some View {
        Image(systemName:name).font(.system(size:18,weight:.medium)).foregroundStyle(.white)
            .frame(width:46,height:46).background(.black.opacity(0.45),in:Circle())
    }
    private func round(_ name: String,_ label: String,action: @escaping () -> Void) -> some View {
        Button(action:action) { face(name) }.buttonStyle(TapStyle()).accessibilityLabel(label)
    }
}

private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    }
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        if let layer = view.layer as? AVCaptureVideoPreviewLayer {
            layer.session = session
            layer.videoGravity = .resizeAspectFill
        }
        return view
    }
    func updateUIView(_ view: Surface, context: Context) {}
}

/// Published values change on the main queue; the session is only touched on its own queue.
private final class Camera: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    enum State { case starting, ready, denied, missing }
    @Published var state = State.starting
    @Published var shooting = false
    @Published var torch = false
    @Published var hasTorch = false
    var taken: ((UIImage) -> Void)?
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label:"camera")
    private var device: AVCaptureDevice?
    private var wanted = false

    @MainActor func start() {
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        queue.async { self.wanted = true }
        AVCaptureDevice.requestAccess(for:.video) { @Sendable allowed in
            guard allowed else { return self.show(.denied) }
            self.queue.async { self.open() }
        }
    }
    private func show(_ value: State) { DispatchQueue.main.async { self.state = value } }
    private func open() {
        guard wanted else { return }
        if device == nil {
            // The multi lens cameras switch to macro on their own for small print.
            let found = AVCaptureDevice.default(.builtInTripleCamera,for:.video,position:.back)
                ?? AVCaptureDevice.default(.builtInDualWideCamera,for:.video,position:.back)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera,for:.video,position:.back)
            guard let camera = found, let input = try? AVCaptureDeviceInput(device:camera) else { return show(.missing) }
            session.automaticallyConfiguresApplicationAudioSession = false
            session.beginConfiguration()
            session.sessionPreset = .photo
            guard session.canAddInput(input), session.canAddOutput(output) else {
                session.commitConfiguration()
                return show(.missing)
            }
            session.addInput(input)
            session.addOutput(output)
            session.commitConfiguration()
            device = camera
            if let normal = camera.virtualDeviceSwitchOverVideoZoomFactors.first, (try? camera.lockForConfiguration()) != nil {
                camera.videoZoomFactor = CGFloat(truncating:normal)
                camera.unlockForConfiguration()
            }
        }
        session.startRunning()
        let light = device?.hasTorch == true
        DispatchQueue.main.async { self.hasTorch = light; self.state = .ready }
    }
    @MainActor func stop() {
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
        torch = false
        queue.async {
            self.wanted = false
            if self.session.isRunning { self.session.stopRunning() }
        }
    }
    func toggleTorch() {
        let on = !torch
        torch = on
        queue.async {
            guard let device = self.device, (try? device.lockForConfiguration()) != nil else { return }
            device.torchMode = on ? .on : .off
            device.unlockForConfiguration()
        }
    }
    @MainActor func shoot() {
        guard !shooting else { return }
        shooting = true
        let angle: CGFloat
        switch UIDevice.current.orientation {
        case .landscapeLeft: angle = 0
        case .landscapeRight: angle = 180
        case .portraitUpsideDown: angle = 270
        default: angle = 90
        }
        queue.async {
            guard self.session.isRunning, let line = self.output.connection(with:.video) else {
                DispatchQueue.main.async { self.shooting = false }
                return
            }
            if line.isVideoRotationAngleSupported(angle) { line.videoRotationAngle = angle }
            self.output.capturePhoto(with:AVCapturePhotoSettings(),delegate:self)
        }
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let image = photo.fileDataRepresentation().flatMap(UIImage.init(data:))
        DispatchQueue.main.async {
            self.shooting = false
            if let image { self.taken?(image) }
        }
    }
}
