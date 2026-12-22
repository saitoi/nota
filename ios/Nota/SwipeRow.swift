import SwiftUI
import UIKit

/// O que um lado da linha faz ao ser arrastado.
struct SwipeAction {
    let label: String
    let symbol: String
    let color: Color
    let perform: () -> Void
}

/// Linha da lista com ações ao arrastar: um quadrado de vidro, de cantos suaves, que cresce com o dedo.
/// Arrastar um pouco abre o botão; arrastar até passar da metade já executa.
struct SwipeRow<Content: View>: View {
    let id: String
    /// A linha aberta: só uma por vez.
    @Binding var open: String?
    /// Arrastar para a direita.
    var leading: SwipeAction?
    /// Arrastar para a esquerda.
    var trailing: SwipeAction?
    let tap: () -> Void
    @ViewBuilder let content: Content

    @State private var offset: CGFloat = 0
    /// Onde a linha estava quando o arraste começou.
    @State private var base: CGFloat?
    @State private var width: CGFloat = 1
    /// O arraste passou do ponto em que soltar já executa.
    @State private var armed = false

    private var action: SwipeAction? { offset > 0 ? leading : offset < 0 ? trailing : nil }

    var body: some View {
        Button {
            if offset == 0 { tap() } else { close() }
        } label: {
            content
                .padding(.horizontal, 16)
                .padding(.vertical, 15)
                .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .modifier(SwipeMotion(offset: offset, armed: armed, leading: leading, trailing: trailing, finish: finish))
        .clipped()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        .gesture(HorizontalPan(changed: drag, ended: release))
        .sensoryFeedback(.impact(weight: .medium), trigger: armed) { _, now in now }
        .onChange(of: open) { if open != id, offset != 0, base == nil { close() } }
        .listRowInsets(EdgeInsets())
        .alignmentGuide(.listRowSeparatorLeading) { _ in 16 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width - 16 }
        .accessibilityActions {
            if let leading { Button(leading.label, action: leading.perform) }
            if let trailing { Button(trailing.label, action: trailing.perform) }
        }
    }

    private func drag(_ translation: CGFloat) {
        if base == nil {
            base = offset
            open = id
        }
        let wanted = (base ?? 0) + translation
        // Sem ação daquele lado, a linha não sai do lugar.
        offset = min(leading == nil ? 0 : width, max(trailing == nil ? 0 : -width, wanted))
        let passed = Swipe.fires(offset, width: width)
        if passed != armed { armed = passed }
    }

    private func release(_ velocity: CGFloat) {
        base = nil
        if armed, let action {
            finish(action)
            return
        }
        withAnimation(Swipe.motion) { offset = Swipe.rest(offset, velocity: velocity) }
        if offset == 0, open == id { open = nil }
    }

    private func finish(_ action: SwipeAction) {
        close()
        action.perform()
    }

    private func close() {
        armed = false
        withAnimation(Swipe.motion) { offset = 0 }
        if open == id { open = nil }
    }
}

/// Move a linha e desenha o botão a partir do mesmo valor, quadro a quadro: assim o vidro cresce, estica
/// e encolhe junto com a linha, mesmo num arraste rápido.
private struct SwipeMotion: ViewModifier, Animatable {
    var offset: CGFloat
    let armed: Bool
    let leading: SwipeAction?
    let trailing: SwipeAction?
    let finish: (SwipeAction) -> Void

    var animatableData: CGFloat {
        get { offset }
        set { offset = newValue }
    }

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .background(alignment: offset > 0 ? .leading : .trailing) {
                // Abaixo de 2 pontos é só o balanço final da mola.
                if abs(offset) > 2, let action = offset > 0 ? leading : trailing { button(action) }
            }
            // O valor já chega animado; sem isto a linha animaria de novo, atrasada em relação ao botão.
            .animation(nil, value: offset)
    }

    private func button(_ action: SwipeAction) -> some View {
        Button {
            finish(action)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: action.symbol).font(.body.weight(.semibold))
                    .scaleEffect(armed ? 1.2 : 1)
                    .animation(.agile, value: armed)
                Text(action.label).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .frame(width: Swipe.width(offset))
            .frame(maxHeight: .infinity)
            .contentShape(.rect(cornerRadius: Swipe.corner))
            .glassEffect(.regular.tint(action.color).interactive(), in: .rect(cornerRadius: Swipe.corner))
        }
        .buttonStyle(.plain)
        .padding(.vertical, 6)
        .scaleEffect(Swipe.progress(offset))
        .opacity(Swipe.progress(offset))
        .frame(width: abs(offset))
        .accessibilityHidden(true)
    }
}

/// As contas do arraste, separadas da tela para poderem ser testadas.
enum Swipe {
    /// Quanto a linha anda para mostrar o botão: ele e a folga dos dois lados.
    static let opened: CGFloat = 88
    static let gap: CGFloat = 10
    static let corner: CGFloat = 20
    /// Um pouco mais calmo que o resto do app, para o vidro acompanhar.
    static let motion = Animation.snappy(duration: 0.38, extraBounce: 0.06)

    /// O botão começa pequeno e chega ao tamanho cheio quando a linha está aberta…
    static func progress(_ offset: CGFloat) -> CGFloat { min(1, abs(offset) / opened) }
    /// …e, passando disso, estica com o dedo.
    static func width(_ offset: CGFloat) -> CGFloat { max(opened, abs(offset)) - gap * 2 }

    static func fires(_ offset: CGFloat, width: CGFloat) -> Bool { abs(offset) > width * 0.5 }

    /// Onde a linha para quando o dedo solta: aberta ou fechada, conforme a posição e o impulso.
    static func rest(_ offset: CGFloat, velocity: CGFloat) -> CGFloat {
        guard offset != 0 else { return 0 }
        let side: CGFloat = offset > 0 ? 1 : -1
        return (offset + velocity * 0.12) * side > opened * 0.45 ? opened * side : 0
    }

    /// Só um movimento claramente horizontal arrasta a linha; o resto continua rolando a lista.
    static func begins(_ velocity: CGPoint) -> Bool { abs(velocity.x) > abs(velocity.y) * 1.3 }
}

/// Destaque discreto da linha enquanto o dedo está nela.
private struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color(.systemFill) : Color(.systemBackground))
    }
}

/// Arraste horizontal do UIKit, que convive com a rolagem da lista.
private struct HorizontalPan: UIGestureRecognizerRepresentable {
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// Onde o dedo tocou, na janela. O iOS zera a translação ao reconhecer o gesto; a posição não.
        var start: CGFloat = 0

        func moved(_ pan: UIPanGestureRecognizer) -> CGFloat { pan.location(in: nil).x - start }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            start = pan.location(in: nil).x - pan.translation(in: nil).x
            return Swipe.begins(pan.velocity(in: nil))
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .began, .changed: changed(context.coordinator.moved(pan))
        case .ended:
            changed(context.coordinator.moved(pan))
            ended(pan.velocity(in: nil).x)
        case .cancelled, .failed: ended(0)
        default: break
        }
    }
}
