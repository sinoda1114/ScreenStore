import AppKit
import Foundation
import Testing
@testable import ScreenStore

@Suite("注釈の編集", .serialized)
@MainActor
struct AnnotationEditingTests {
    private func makeImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private func makeModel(width: Int = 400, height: Int = 300) -> AnnotationEditorModel {
        let suite = "ScreenStoreTests-\(UUID().uuidString)"
        return AnnotationEditorModel(
            baseImage: makeImage(width: width, height: height),
            defaults: UserDefaults(suiteName: suite)!
        )
    }

    /// `rect` (左上原点) の中で、白ではない画素の数。
    private func inkCount(_ image: CGImage, in rect: CGRect) -> Int {
        let rep = NSBitmapImageRep(cgImage: image)
        var count = 0
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) {
                guard let color = rep.colorAt(x: x, y: y) else { continue }
                if min(color.redComponent, color.greenComponent, color.blueComponent) < 0.9 { count += 1 }
            }
        }
        return count
    }

    @Test("枠に入りきらない長い文字も、保存した画像に全部出る")
    func longTextIsNotCutOff() throws {
        let box = CGRect(x: 10, y: 10, width: 160, height: 32)
        let text = Annotation(kind: .text(rect: box, string: "ここを\nクリック\nしてください", fontSize: 20))
        let image = try #require(AnnotationRenderer.flatten(base: makeImage(width: 400, height: 300), annotations: [text]))

        #expect(inkCount(image, in: CGRect(x: 10, y: 60, width: 160, height: 30)) > 0)
    }

    @Test("文字を入力すると枠が高くなり、短い文字では変わらない")
    func textBoxGrows() throws {
        let model = makeModel()
        let box = CGRect(x: 10, y: 10, width: 160, height: 32)
        let text = Annotation(kind: .text(rect: box, string: "", fontSize: 20))
        model.add(text)

        model.setText("短い", for: text.id)
        #expect(model.annotations[0].boundingBox == box)

        model.setText("ここをクリックしてから、次の画面で保存してください", for: text.id)
        #expect(model.annotations[0].boundingBox.height > 60)
        #expect(model.annotations[0].boundingBox.width == 160)
    }

    @Test("ハイライトの色を変えても半透明のままで、塗りの色も変わる")
    func recoloringHighlightKeepsOpacity() {
        let model = makeModel()
        model.add(Annotation(kind: .highlight(rect: CGRect(x: 0, y: 0, width: 50, height: 50)), style: Annotation.highlightStyle))

        model.setCurrentColor(NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))

        let style = model.annotations[0].style
        #expect(style.opacity == 0.35)
        #expect(style.fillColor?.b == 1)
        #expect(style.fillColor?.r == 0)
    }

    @Test("スライダーの連続した変更は 1 回で元に戻り、離した後の変更は別になる")
    func sliderChangesShareOneUndoStep() {
        let model = makeModel()
        model.add(Annotation(kind: .rectangle(rect: CGRect(x: 0, y: 0, width: 50, height: 50))))
        for width in [5, 6, 7] { model.setCurrentLineWidth(CGFloat(width)) }
        model.endStyleEdit()
        model.setCurrentLineWidth(9)

        model.undo()
        #expect(model.annotations[0].style.lineWidth == 7)
        model.undo()
        #expect(model.annotations[0].style.lineWidth == 4)
        #expect(model.annotations.count == 1)
    }

    @Test("ぼかし強度の変更を元に戻せる")
    func blurRadiusIsUndoable() {
        let model = makeModel()
        model.add(Annotation(kind: .blur(rect: CGRect(x: 0, y: 0, width: 50, height: 50), radius: 16)))
        model.setCurrentBlurRadius(30)
        #expect(model.selectedBlurRadius == 30)
        model.undo()
        #expect(model.selectedBlurRadius == 16)
    }

    @Test("空のまま終えた文字の枠は、取り消しの履歴ごと消える")
    func blankTextLeavesNoHistory() {
        let model = makeModel()
        let text = Annotation(kind: .text(rect: CGRect(x: 0, y: 0, width: 100, height: 30), string: "", fontSize: 20))
        model.add(text)
        model.finishTextEditing(id: text.id)
        #expect(model.annotations.isEmpty)
        #expect(model.selectedID == nil)
        #expect(!model.canUndo)
    }

    @Test("既存の文字を空にして終えたときは、元に戻すと文字が戻る")
    func clearingExistingTextIsUndoable() {
        let model = makeModel()
        let text = Annotation(kind: .text(rect: CGRect(x: 0, y: 0, width: 100, height: 30), string: "残す", fontSize: 20))
        model.add(text)
        model.beginTextEditing(id: text.id)
        model.setText("", for: text.id)
        model.finishTextEditing(id: text.id)
        #expect(model.annotations.isEmpty)
        model.undo()
        #expect(model.annotations == [text])
    }

    @Test("既存の文字を開いて変えずに閉じても、やり直しの履歴は残る")
    func openingTextKeepsRedoHistory() {
        let model = makeModel()
        let text = Annotation(kind: .text(rect: CGRect(x: 0, y: 0, width: 100, height: 30), string: "残す", fontSize: 20))
        model.add(text)
        model.add(Annotation(kind: .rectangle(rect: CGRect(x: 0, y: 0, width: 50, height: 50))))
        model.undo()

        model.beginTextEditing(id: text.id)
        model.setText("残す", for: text.id)
        model.finishTextEditing(id: text.id)

        #expect(model.annotations == [text])
        #expect(model.canUndo)
        model.redo()
        #expect(model.annotations.count == 2)
    }

    @Test("回転後の画像より幅の広い文字の枠は、幅に合わせて折り返す")
    func rotationFitsWideTextBox() {
        let model = makeModel(width: 1000, height: 200)
        let box = CGRect(x: 100, y: 50, width: 300, height: 32)
        model.add(Annotation(kind: .text(rect: box, string: "ここをクリックしてから保存してください", fontSize: 20)))
        model.rotate(.right)
        let rotated = model.annotations[0].boundingBox
        #expect(rotated.width == 200)
        #expect(rotated.height > 32)
        #expect(CGRect(x: 0, y: 0, width: 200, height: 1000).contains(rotated))
    }

    @Test("ぼかしは、下にある注釈も隠す")
    func blurCoversAnnotationsBeneath() throws {
        let area = CGRect(x: 100, y: 100, width: 40, height: 40)
        let line = Annotation(kind: .freehand(points: [CGPoint(x: 105, y: 120), CGPoint(x: 135, y: 120)]))
        let blur = Annotation(kind: .blur(rect: area.insetBy(dx: -40, dy: -40), radius: 30))
        let base = makeImage(width: 400, height: 300)

        let covered = try #require(AnnotationRenderer.flatten(base: base, annotations: [line, blur]))
        let onTop = try #require(AnnotationRenderer.flatten(base: base, annotations: [blur, line]))

        #expect(inkCount(covered, in: area) == 0)
        #expect(inkCount(onTop, in: area) > 0)
    }

    @Test("回転しても文字の枠の大きさは変わらず、画像の中に収まる")
    func rotationKeepsTextBoxSize() {
        let model = makeModel(width: 400, height: 300)
        model.add(Annotation(kind: .text(rect: CGRect(x: 0, y: 0, width: 160, height: 32), string: "abc", fontSize: 20)))
        model.rotate(.right)
        let box = model.annotations[0].boundingBox
        #expect(box.size == CGSize(width: 160, height: 32))
        #expect(CGRect(x: 0, y: 0, width: 300, height: 400).contains(box))
    }
}
