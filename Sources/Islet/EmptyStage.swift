import IsletKit
import SwiftUI

/// First launch (no host, no sessions): the terminal island is the stage. The island already stands for what is on the host Mac,
/// and without sessions it is empty, so using it changes no terminal's columns. No sessions means no composer.
/// Each of the two option cards says in one sentence what the host Mac needs; the app doesn't include Tailscale.
/// Step 5: the SSH card turns the island into a form + 5-step check (HostSetup.swift); the Tailscale card is the direct connection form + 4-step check
/// (DirectSetup.swift, second half of step 5); “Try the Demo First” works.
struct EmptyStage: View {
    @ObservedObject var model: AppModel

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.islandRadius, style: .continuous)
    }

    /// The oat islander from the icon, eyes closed (the done pose), no amber glow
    private static let sleeper: Session = {
        var s = Session(id: "empty", name: "", branch: "", status: .done, elapsed: "", prompt: "")
        s.colorIndex = Theme.oatIndex
        s.sprout = .pair
        return s
    }()

    var body: some View {
        Group {
            if let setup = model.emptySetup {
                HostSetupView(setup: setup, embedded: true, onBack: {
                    setup.close()
                    model.emptySetup = nil
                })
                .onAppear { setup.model = model }
            } else {
                chooser
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(Theme.solid))
        .overlay(shape.strokeBorder(Theme.edgeSolid, lineWidth: 1))
    }

    private func open(_ kind: HostConfig.Kind) {
        model.emptySetup = model.makeSetup(.add, kind: kind)
        AppLog.write("空状态：点了 \(kind == .tailscale ? "Tailscale 直连" : "SSH")")
    }

    private var chooser: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 22) {
                SleepingIslander(session: Self.sleeper)
                VStack(spacing: 8) {
                    Text(L("Connect islet to the Mac running Claude Code"))
                        .font(Theme.ui(17, .semibold))
                        .foregroundStyle(Theme.t1)
                    Text(L("Sessions keep running on that Mac; here you just watch, type and approve"))
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.t3)
                }
                HStack(spacing: 14) {
                    OptionCard(
                        tag: "SSH", title: L("Address + Login"),
                        lines: [L("Needs Remote Login on that Mac"), L("Gives an install command if needed")],
                        hint: L("Enter the address and user, then pick a private key or use a password once")) { open(.ssh) }
                        .background(DevMarker(id: "option-ssh"))
                    OptionCard(
                        tag: "TAILSCALE DIRECT", title: L("Address + Pairing Code"),
                        lines: [L("Tailscale installed on both Macs"), L("Run one command on that Mac")],
                        hint: L("Run one install command on that Mac; it prints the address and a pairing code")) { open(.tailscale) }
                        .background(DevMarker(id: "option-ts"))
                }
                .padding(.top, 6)
                Button(L("Try the Demo First")) { model.loadDemo() }
                    .buttonStyle(PlainTextButtonStyle())
                    .padding(.top, 4)
                    .background(DevMarker(id: "empty-demo"))
            }
            .padding(.horizontal, 40)
            Spacer(minLength: 0)
        }
    }
}

/// Option card for a connection type: one layer of ink on the black island, no glass (glass doesn't go on a black island)
private struct OptionCard: View {
    let tag: String
    let title: String
    let lines: [String]
    var hint = ""
    var onTap: () -> Void = {}
    @State private var hovered = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
    }

    var body: some View {
        // A button, not a tap gesture: works from the keyboard (Tab, Space) and with clicks synthesized by the dev script (step 5)
        Button(action: onTap) { card }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
            .help(hint)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tag)
                .readout(.tag)
                .foregroundStyle(Theme.t2)
            Text(title)
                .font(Theme.ui(14, .semibold))
                .foregroundStyle(Theme.t1)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines, id: \.self) { l in
                    Text(l)
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.t3)
                }
            }
        }
        .padding(16)
        .frame(width: Theme.s(236), height: Theme.s(128), alignment: .topLeading)
        .background(shape.fill(Theme.ink(hovered ? 0.10 : 0.06)))
        .overlay(shape.strokeBorder(hovered ? Theme.edgeHover : Theme.edgeSolid, lineWidth: 1))
        .contentShape(shape)
    }
}

/// Empty state: the islander (88 pt) sitting on an island mound drawn in the same design space.
/// The stage is solid black, so the mound is ink 0.10 over black (opaque, so it hides the body's bottom)
/// with the usual light-top, dark-bottom edge
private struct SleepingIslander: View {
    let session: Session
    private static let size: CGFloat = 88

    var body: some View {
        let mound = IslandMound()
        Islander(session: session, size: Self.size)
            .overlay {
                ZStack {
                    mound.fill(Theme.solid)
                    mound.fill(Theme.ink(0.10))
                    // Light top, dark bottom over the mound itself (y 90...115 of the design square), not the whole frame
                    mound.stroke(
                        LinearGradient(colors: [Theme.ink(0.20), Theme.ink(0.04)],
                                       startPoint: UnitPoint(x: 0.5, y: 0.90), endPoint: UnitPoint(x: 0.5, y: 1.15)),
                        lineWidth: 1)
                }
                .frame(width: Self.size, height: Self.size)
            }
            // The mound reaches y 115 of the 100-unit square: leave room for it below
            .padding(.bottom, Self.size * 0.15)
    }
}
