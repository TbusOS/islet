import IsletKit
import SwiftUI

/// Home page (no host yet): the islander, one sentence, one button. Everything else waits until there is a host:
/// the sidebar, the filter bar and + slide in then (RootView). The big button opens the SSH form, the first small
/// link the direct Tailscale form; what each needs on the host Mac is explained there (HostForm.swift, DirectSetup.swift).
/// The islander reacts to the mouse, and to a person in front of the camera after “Play with It” (Play.swift, DESIGN.md §28)
struct EmptyStage: View {
    @ObservedObject var model: AppModel
    @StateObject private var brain = PlayBrain()

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.islandRadius, style: .continuous)
    }

    var body: some View {
        Group {
            if let setup = model.emptySetup {
                HostSetupView(setup: setup, embedded: true, onBack: {
                    setup.close()
                    model.emptySetup = nil
                })
                .onAppear { setup.model = model }
            } else {
                home
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(Theme.solid))
        .overlay(shape.strokeBorder(Theme.edgeSolid, lineWidth: 1))
        .clipShape(shape)
    }

    private func open(_ kind: HostConfig.Kind) {
        model.emptySetup = model.makeSetup(.add, kind: kind)
        AppLog.write("空状态：点了 \(kind == .tailscale ? "Tailscale 直连" : "SSH")")
    }

    private var home: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                PuppetView(brain: brain)
                    .background(DevMarker(id: "islander"))
                if let bubble = brain.bubble {
                    let seat = PlayBrain.seat(geo.size, brain.camera == .off ? 0 : 1)
                    let at = CGPoint(x: seat.ground.x + 56 * seat.unit, y: seat.ground.y - 62 * seat.unit)
                    NameBubble(brain: brain, bubble: bubble, at: CGPoint(x: at.x + 100, y: at.y))
                        .id(bubble)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .offset(x: at.x, y: at.y - 40)
                        .transition(Motion.reduced ? .opacity : .scale(scale: 0.8, anchor: .leading).combined(with: .opacity))
                }
                if let says = brain.says {
                    // Between the score and the top of its head
                    let seat = PlayBrain.seat(geo.size, 1)
                    GameWords(says: says)
                        .frame(maxWidth: .infinity)
                        .frame(height: Theme.s(70))
                        .offset(y: max(geo.size.height * 0.035 + Theme.s(46), seat.ground.y - 106 * seat.unit - Theme.s(70)))
                        .allowsHitTesting(false)
                }
                if let lesson = brain.lesson {
                    let seat = PlayBrain.seat(geo.size, 1)
                    LessonWords(lesson: lesson)
                        .frame(maxWidth: .infinity)
                        .offset(y: max(geo.size.height * 0.05, seat.ground.y - 112 * seat.unit - Theme.s(60)))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                if let match = brain.match {
                    ScorePill(brain: brain, match: match)
                        .frame(maxWidth: .infinity)
                        .padding(.top, max(14, geo.size.height * 0.035))
                        .transition(.opacity)
                }
                if brain.camera == .off, brain.choosing {
                    ThrowPicker(brain: brain)
                        .frame(maxWidth: .infinity)
                        .padding(.top, geo.size.height * 0.60)
                        .transition(.opacity)
                } else if brain.camera == .off {
                    words
                        .padding(.top, geo.size.height * 0.60)
                        .transition(.opacity)
                } else {
                    PlayBar(brain: brain)
                        .frame(maxWidth: .infinity)
                        .padding(.top, geo.size.height * 0.84)
                        .transition(.opacity)
                }
            }
            .animation(Motion.reduced ? nil : .easeInOut(duration: 0.3), value: brain.camera == .off)
            .animation(Motion.reduced ? nil : .spring(duration: 0.35), value: brain.bubble)
            .animation(Motion.reduced ? nil : .easeInOut(duration: 0.25), value: brain.match)
            .animation(Motion.reduced ? nil : .spring(duration: 0.18), value: brain.says)
            .animation(Motion.reduced ? nil : .easeOut(duration: 0.15), value: brain.lesson)
            .animation(Motion.reduced ? nil : .easeInOut(duration: 0.25), value: brain.choosing)
        }
        .onDisappear { brain.leave() }
    }

    private var words: some View {
        VStack(spacing: 22) {
            Text(L("Connect Your Other Mac"))
                .font(Theme.ui(20, .semibold))
                .foregroundStyle(Theme.t1)
            Button { open(.ssh) } label: {
                Text(L("Get Started")).font(Theme.ui(14, .semibold)).padding(.horizontal, 10).padding(.vertical, 4)
            }
            .buttonStyle(PrimaryButtonStyle(minWidth: 132))
            .background(DevMarker(id: "option-ssh"))
            HStack(spacing: 22) {
                Button(L("Use Tailscale")) { open(.tailscale) }
                    .background(DevMarker(id: "option-ts"))
                Button(L("See a Demo")) { model.loadDemo() }
                    .background(DevMarker(id: "empty-demo"))
                Button(brain.name.map { L("Play with %@", $0) } ?? L("Play with It")) { brain.play() }
                    .help(L("Turns the camera on: it copies your head, eyes, mouth and hands"))
                    .background(DevMarker(id: "play"))
            }
            .buttonStyle(PlainTextButtonStyle())
            if let note = brain.note {
                Text(note).font(Theme.ui(12)).foregroundStyle(Theme.t3).transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .multilineTextAlignment(.center)
    }
}
