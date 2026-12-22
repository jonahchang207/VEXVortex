import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    // Flutter covers itself with a copy of the launch screen until its first
    // frame. Most of the wait is there, so the loading bar has to run there.
    if let splash = (window?.rootViewController as? FlutterViewController)?.splashScreenView {
      LaunchBar.add(to: splash)
    }
  }
}

/// The red length running along the launch picture's track. Core Animation
/// moves it outside the app's process, so it stays smooth while the main
/// thread is busy starting Flutter.
///
/// lib/ui/screens/launch_screen.dart draws the same bar. Both take their phase
/// from the clock, so one hands over to the other without a jump.
private final class LaunchBar: UIView {
  private static let size = CGSize(width: 120, height: 3)
  /// The track's middle, below the middle of the 200 x 208 picture.
  private static let drop: CGFloat = 101.5
  private static let period: CFTimeInterval = 1.1

  private let run = CALayer()

  static func add(to splash: UIView) {
    let bar = LaunchBar()
    bar.translatesAutoresizingMaskIntoConstraints = false
    splash.addSubview(bar)
    NSLayoutConstraint.activate([
      bar.widthAnchor.constraint(equalToConstant: size.width),
      bar.heightAnchor.constraint(equalToConstant: size.height),
      bar.centerXAnchor.constraint(equalTo: splash.centerXAnchor),
      bar.centerYAnchor.constraint(equalTo: splash.centerYAnchor, constant: drop),
    ])
  }

  private init() {
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    clipsToBounds = true
    layer.cornerRadius = Self.size.height / 2
    let length = Self.size.width * 0.4
    run.backgroundColor = UIColor(red: 0xD2 / 255, green: 0x26 / 255, blue: 0x30 / 255, alpha: 1).cgColor
    run.cornerRadius = Self.size.height / 2
    run.frame = CGRect(x: (Self.size.width - length) / 2, y: 0, width: length, height: Self.size.height)
    layer.addSublayer(run)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    // Reduce Motion: the length rests in the middle of the track.
    guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
    let length = run.bounds.width
    let move = CABasicAnimation(keyPath: "position.x")
    move.fromValue = -length / 2
    move.toValue = Self.size.width + length / 2
    move.duration = Self.period
    move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    move.repeatCount = .infinity
    move.timeOffset = Date().timeIntervalSince1970.truncatingRemainder(dividingBy: Self.period)
    run.add(move, forKey: "run")
  }
}
