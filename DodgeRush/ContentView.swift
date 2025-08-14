//
//  ContentView.swift
//  DodgeRush
//
//  Created by Cameron on 8/11/25.
//
// ======================
// ContentView.swift — FULL GAME (Joystick + Analog Move + Auto-Center + Fire-as-Score)
// - Start menu with leaderboard
// - Triangle ship above a bottom control bar (left joystick, right fire)
// - Survival score (+1/sec). Each bullet costs 1 point (ammo = score)
// - Falling obstacles with collisions
// - Bullet hits spawn particle pops; ship collision → game over
// - Pause & Game Over overlays
// ======================

import SwiftUI

// MARK: - Models
struct Player: Identifiable {
    let id = UUID()
    var size: CGSize
    var pos: CGPoint           // center point
    var velX: CGFloat = 0      // px per frame
}

struct Obstacle: Identifiable {
    let id = UUID()
    var rect: CGRect
    var speed: CGFloat
}

struct Bullet: Identifiable {
    let id = UUID()
    var pos: CGPoint
    var radius: CGFloat
    var speed: CGFloat
}

struct Particle: Identifiable {
    let id = UUID()
    var pos: CGPoint
    var vel: CGVector
    var life: CGFloat   // 1 → 0
    var size: CGFloat
}

// MARK: - Game State
final class GameState: ObservableObject {
    enum Phase { case menu, playing, paused, gameOver }

    // World
    @Published var screenSize: CGSize = .zero
    @Published var playAreaBottomInset: CGFloat = 0 // reserved for controls

    // Entities
    @Published var player = Player(size: .init(width: 40, height: 40), pos: .zero)
    @Published var obstacles: [Obstacle] = []
    @Published var bullets: [Bullet] = []
    @Published var particles: [Particle] = []

    // Input (from joystick)
    @Published var inputX: CGFloat = 0 // -1...1
    private let deadzone: CGFloat = 0.08
    private let maxSpeed: CGFloat = 12.0     // px/frame at full deflection
    private let velocityEasing: CGFloat = 0.25 // subtle auto-centering assist

    // Progress
    @Published var score: Int = 0
    @Published var highScore: Int = UserDefaults.standard.integer(forKey: "HighScore")
    @Published var phase: Phase = .menu
    @Published var leaderboard: [Int] = UserDefaults.standard.array(forKey: "Leaderboard") as? [Int] ?? []

    // Firing
    @Published var isFiring: Bool = false
    private var fireCooldownFrames: Int = 0
    private let fireRateFrames: Int = 2   // ~30 bullets/sec at 60 fps

    // Internals
    private var spawnAccumulator: CGFloat = 0
    private var rng = SystemRandomNumberGenerator()
    private var frameCounter: Int = 0

    // MARK: - Lifecycle
    func startGame() {
        obstacles.removeAll(); bullets.removeAll(); particles.removeAll()
        score = 10                    // small starting ammo for instant test fire
        spawnAccumulator = 0
        frameCounter = 0
        fireCooldownFrames = 0
        isFiring = false
        inputX = 0
        player.size = .init(width: 40, height: 40)
        player.velX = 0
        // place the ship above the control area
        player.pos = .init(x: screenSize.width/2, y: max(80, screenSize.height - playAreaBottomInset - 80))
        phase = .playing
    }

    func backToMenu() {
        phase = .menu
        obstacles.removeAll(); bullets.removeAll(); particles.removeAll()
        isFiring = false
        inputX = 0
    }

    func pauseToggle() { if phase == .playing { phase = .paused } else if phase == .paused { phase = .playing } }

    // MARK: - Per-frame update
    func update() {
        guard phase == .playing, screenSize != .zero else { return }
        frameCounter += 1

        // Survival score: +1 per second
        if frameCounter % 60 == 0 { score += 1 }

        // --- Analog movement with deadzone + power curve + auto-centering assist ---
        var x = inputX
        if abs(x) < deadzone { x = 0 }
        else {
            let sgn: CGFloat = x >= 0 ? 1 : -1
            let norm = (abs(x) - deadzone) / (1 - deadzone) // 0..1
            x = pow(norm, 1.5) * sgn                         // eased -1..1
        }
        let targetVel = x * maxSpeed
        player.velX += (targetVel - player.velX) * velocityEasing
        player.pos.x += player.velX
        // clamp within screen
        let halfW = player.size.width/2
        player.pos.x = min(max(player.pos.x, halfW), screenSize.width - halfW)

        // Difficulty curve
        let spawnEvery: CGFloat = max(10, 52 - CGFloat(score) * 0.25)
        let baseSpeed: CGFloat = 3.2 + CGFloat(score) * 0.018

        // Move obstacles & cull
        for i in obstacles.indices { obstacles[i].rect.origin.y += obstacles[i].speed }
        obstacles.removeAll { $0.rect.minY > screenSize.height + 24 }

        // Spawn obstacles
        spawnAccumulator += 1
        if spawnAccumulator >= spawnEvery {
            spawnAccumulator = 0
            spawnObstacle(speed: baseSpeed)
        }

        // Firing
        if fireCooldownFrames > 0 { fireCooldownFrames -= 1 }
        if isFiring, fireCooldownFrames == 0, score > 0 {
            fireBullet()
            score = max(0, score - 1)   // bullet cost
            fireCooldownFrames = fireRateFrames
        }

        // Move bullets & cull
        for i in bullets.indices { bullets[i].pos.y -= bullets[i].speed }
        bullets.removeAll { $0.pos.y < -20 }

        // Bullet vs obstacle
        if !bullets.isEmpty && !obstacles.isEmpty {
            var rmBullets: Set<UUID> = []
            var rmObstacles: Set<UUID> = []
            for b in bullets {
                let bRect = CGRect(x: b.pos.x - b.radius, y: b.pos.y - b.radius, width: b.radius*2, height: b.radius*2)
                for o in obstacles where o.rect.intersects(bRect) {
                    rmBullets.insert(b.id)
                    rmObstacles.insert(o.id)
                    spawnParticles(at: CGPoint(x: o.rect.midX, y: o.rect.midY), count: 10)
                }
            }
            if !rmBullets.isEmpty { bullets.removeAll { rmBullets.contains($0.id) } }
            if !rmObstacles.isEmpty { obstacles.removeAll { rmObstacles.contains($0.id) } }
        }

        // Particles
        if !particles.isEmpty {
            for i in particles.indices {
                particles[i].pos.x += particles[i].vel.dx
                particles[i].pos.y += particles[i].vel.dy
                particles[i].vel.dy += 0.15       // gravity
                particles[i].life -= 0.03
            }
            particles.removeAll { $0.life <= 0 }
        }

        // Player collision
        let shipRect = CGRect(
            x: player.pos.x - player.size.width/2,
            y: player.pos.y - player.size.height/2,
            width: player.size.width,
            height: player.size.height
        )
        for o in obstacles where o.rect.intersects(shipRect) { gameOver(); break }
    }

    private func fireBullet() {
        let start = CGPoint(x: player.pos.x, y: player.pos.y - player.size.height/2 - 4)
        bullets.append(Bullet(pos: start, radius: 3, speed: 12))
    }

    private func spawnObstacle(speed: CGFloat) {
        let w = CGFloat.random(in: 32...140, using: &rng)
        let h = CGFloat.random(in: 18...36, using: &rng)
        let x = CGFloat.random(in: 0...max(1, screenSize.width - w), using: &rng)
        let rect = CGRect(x: x, y: -h, width: w, height: h)
        let s = speed + CGFloat.random(in: -0.7...0.9, using: &rng)
        obstacles.append(Obstacle(rect: rect, speed: max(1.6, s)))
    }

    private func spawnParticles(at point: CGPoint, count: Int) {
        for _ in 0..<count {
            let angle = CGFloat.random(in: 0..<(2 * .pi), using: &rng)
            let spd = CGFloat.random(in: 2.5...6.0, using: &rng)
            let vx = cos(angle) * spd
            let vy = sin(angle) * spd * 0.7 - 0.5
            let sz = CGFloat.random(in: 2.0...4.5, using: &rng)
            particles.append(Particle(pos: point, vel: .init(dx: vx, dy: vy), life: 1.0, size: sz))
        }
    }

    private func gameOver() {
        phase = .gameOver
        if score > highScore { highScore = score; UserDefaults.standard.set(highScore, forKey: "HighScore") }
        leaderboard.append(score)
        leaderboard.sort(by: >)
        if leaderboard.count > 10 { leaderboard = Array(leaderboard.prefix(10)) }
        UserDefaults.standard.set(leaderboard, forKey: "Leaderboard")
        isFiring = false
        inputX = 0
    }

    func clearLeaderboard() { leaderboard.removeAll(); UserDefaults.standard.set(leaderboard, forKey: "Leaderboard") }
}

// MARK: - Shapes
struct ShipShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        // upward triangle
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))  // tip
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - ContentView
struct ContentView: View {
    @StateObject private var game = GameState()
    @State private var tick = Timer.publish(every: 1.0/60.0, on: .main, in: .common).autoconnect()

    private let controlHeight: CGFloat = 140 // bottom control area height

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // Background
                LinearGradient(colors: [.black, Color(white: 0.06)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()

                // Stars (subtle)
                Canvas { ctx, size in
                    for i in 0..<60 {
                        let x = CGFloat(i * 17 % Int(size.width))
                        var y = CGFloat((i * 53) % 900)
                        y += CGFloat(Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2)) * 30
                        ctx.fill(Circle().path(in: CGRect(x: x, y: y, width: 2, height: 2)), with: .color(.white.opacity(0.35)))
                    }
                }
                .allowsHitTesting(false)

                switch game.phase {
                case .menu:
                    startMenu
                case .playing, .paused, .gameOver:
                    gameplay
                }

                // Bottom control bar (always on top)
                controlsOverlay
                    .frame(height: controlHeight)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(edges: .bottom)
                    .zIndex(20)
            }
            .onAppear {
                game.screenSize = geo.size
                game.playAreaBottomInset = controlHeight + 8
                // Ensure ship sits above control bar if returning from background/menu
                game.player.pos.y = max(80, geo.size.height - game.playAreaBottomInset - 80)
            }
        }
        .statusBarHidden(true)
        .preferredColorScheme(.dark)
        .onReceive(tick) { _ in game.update() }
    }

    // MARK: - Start Menu
    private var startMenu: some View {
        VStack(spacing: 24) {
            Text("DodgeRush")
                .font(.system(size: 48, weight: .heavy))
            Text("High Score: \(game.highScore)")
                .font(.headline)
                .foregroundStyle(.secondary)

            Button { game.playAreaBottomInset = controlHeight + 8; game.startGame() } label: {
                Text("Play")
                    .font(.title2.bold())
                    .padding(.horizontal, 36).padding(.vertical, 12)
                    .background(.blue, in: Capsule()).foregroundStyle(.white)
            }

            // Leaderboard
            VStack(alignment: .leading, spacing: 8) {
                HStack { Label("Leaderboard", systemImage: "trophy.fill").font(.headline); Spacer(); if !game.leaderboard.isEmpty { Button("Clear") { game.clearLeaderboard() }.buttonStyle(.bordered) } }
                if game.leaderboard.isEmpty { Text("No scores yet. Dodge some blocks!").foregroundStyle(.secondary) }
                else { ScrollView { VStack(alignment: .leading, spacing: 6) { ForEach(Array(game.leaderboard.enumerated()), id: \.offset) { idx, val in HStack { Text("#\(idx+1)").monospacedDigit().frame(width: 36, alignment: .leading); Text("\(val)").monospacedDigit(); Spacer() }.padding(.vertical, 6).padding(.horizontal, 12).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12)) } } }.frame(maxHeight: 260) }
            }
            .padding()
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 24))
            .padding(.horizontal)
        }
        .padding(24)
    }

    // MARK: - Gameplay
    private var gameplay: some View {
        ZStack {
            // Obstacles
            ForEach(game.obstacles) { o in
                RoundedRectangle(cornerRadius: 6)
                    .fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.25), lineWidth: 1))
                    .frame(width: o.rect.width, height: o.rect.height)
                    .position(x: o.rect.midX, y: o.rect.midY)
                    .shadow(radius: 4, y: 2)
            }

            // Bullets
            ForEach(game.bullets) { b in
                Circle()
                    .fill(.white)
                    .frame(width: b.radius*2, height: b.radius*2)
                    .position(x: b.pos.x, y: b.pos.y)
                    .shadow(radius: 2)
            }

            // Particles
            ForEach(game.particles) { p in
                Circle()
                    .fill(.orange.opacity(Double(max(0, p.life))))
                    .frame(width: p.size, height: p.size)
                    .position(x: p.pos.x, y: p.pos.y)
            }

            // Ship
            ShipShape()
                .fill(.blue)
                .overlay(ShipShape().stroke(.white.opacity(0.4), lineWidth: 1))
                .frame(width: game.player.size.width, height: game.player.size.height)
                .position(x: game.player.pos.x, y: game.player.pos.y)
                .shadow(radius: 10)

            // Muzzle flash when firing
            if game.isFiring && game.score > 0 {
                Capsule()
                    .fill(.yellow)
                    .frame(width: 4, height: 14)
                    .position(x: game.player.pos.x, y: game.player.pos.y - game.player.size.height/2 - 10)
                    .opacity(0.9)
                    .transition(.opacity)
            }

            // HUD
            hud
                .zIndex(10)

            if game.phase == .paused { pausedOverlay }
            if game.phase == .gameOver { gameOverOverlay }
        }
        .padding(.bottom, game.playAreaBottomInset)
    }

    // MARK: - Controls (Joystick + Fire)
    private var controlsOverlay: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(Color.black.opacity(0.12))
                .padding(.horizontal, 8)

            HStack {
                // Joystick (left)
                JoystickView(valueX: $game.inputX)
                    .padding(.leading, 16)

                Spacer()

                // Fire (right)
                FireButton(isFiring: $game.isFiring, canFire: Binding(get: { game.score > 0 && game.phase == .playing }, set: { _ in }))
                    .padding(.trailing, 20)
            }
            .padding(.vertical, 12)
        }
    }

    // MARK: - HUD & Overlays
    private var hud: some View {
        VStack {
            HStack {
                Label("\(game.score)", systemImage: "clock.fill")
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                Spacer()
                HStack(spacing: 8) {
                    Button { game.pauseToggle() } label: { Image(systemName: game.phase == .paused ? "play.fill" : "pause.fill").padding(10) }.buttonStyle(.borderedProminent)
                    Button { game.backToMenu() } label: { Image(systemName: "xmark.circle.fill").padding(10) }.buttonStyle(.bordered)
                }
            }
            .font(.headline)
            .padding()
            Spacer()
        }
    }

    private var pausedOverlay: some View {
        VStack(spacing: 16) {
            Text("Paused").font(.system(size: 36, weight: .bold))
            HStack(spacing: 12) {
                Button { game.pauseToggle() } label: { Label("Resume", systemImage: "play.fill").padding(.horizontal, 18).padding(.vertical, 10).background(.blue, in: Capsule()).foregroundStyle(.white) }
                Button { game.backToMenu() } label: { Label("Menu", systemImage: "house.fill").padding(.horizontal, 18).padding(.vertical, 10).background(.ultraThinMaterial, in: Capsule()) }
            }
        }
        .padding(24)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 24))
        .shadow(radius: 20)
    }

    private var gameOverOverlay: some View {
        VStack(spacing: 16) {
            Text("Game Over").font(.system(size: 42, weight: .bold))
            Text("Score: \(game.score)").font(.title2)
            if game.score >= game.highScore { Text("New High Score!").font(.headline).padding(.horizontal, 12).padding(.vertical, 6).background(.ultraThinMaterial, in: Capsule()) }
            HStack(spacing: 12) {
                Button { game.startGame() } label: { Label("Play Again", systemImage: "arrow.clockwise").padding(.horizontal, 18).padding(.vertical, 10).background(.blue, in: Capsule()).foregroundStyle(.white) }
                Button { game.backToMenu() } label: { Label("Menu", systemImage: "house.fill").padding(.horizontal, 18).padding(.vertical, 10).background(.ultraThinMaterial, in: Capsule()) }
            }
        }
        .padding(24)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 24))
        .shadow(radius: 20)
    }
}

// MARK: - Fire Button
struct FireButton: View {
    @Binding var isFiring: Bool
    var canFire: Binding<Bool>
    @State private var pressing = false

    var body: some View {
        Circle()
            .fill(!canFire.wrappedValue ? .gray : (pressing ? .yellow : .red))
            .frame(width: 80, height: 80)
            .overlay(Image(systemName: "burst.fill").font(.title).foregroundStyle(.white))
            .contentShape(Circle())
            .onLongPressGesture(minimumDuration: 0, maximumDistance: .infinity, pressing: { inProgress in
                pressing = inProgress
                isFiring = canFire.wrappedValue && inProgress
            }, perform: {})
            .animation(.easeOut(duration: 0.12), value: pressing)
            .scaleEffect(pressing ? 0.95 : 1)
            .accessibilityLabel("Fire")
    }
}

// MARK: - Joystick (horizontal)
struct JoystickView: View {
    @Binding var valueX: CGFloat // -1...1
    @State private var knobOffset: CGSize = .zero

    private let baseSize: CGFloat = 110
    private let knobSize: CGFloat = 56

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(0.08))
                .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 2))
                .frame(width: baseSize, height: baseSize)

            Circle()
                .fill(Color.blue.opacity(0.9))
                .frame(width: knobSize, height: knobSize)
                .offset(knobOffset)
                .shadow(radius: 6)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            let r = (baseSize - knobSize) / 2
                            let dx = max(-r, min(r, g.translation.width))
                            knobOffset = CGSize(width: dx, height: 0)
                            valueX = dx / r
                        }
                        .onEnded { _ in
                            withAnimation(.easeOut(duration: 0.15)) { knobOffset = .zero }
                            valueX = 0
                        }
                )
        }
        .frame(width: baseSize, height: baseSize)
        .contentShape(Circle())
        .padding(.leading, 8)
    }
}
