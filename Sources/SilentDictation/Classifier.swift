import Foundation

struct Prediction: Codable {
    /// Ranked best first. Empty means the take was rejected.
    var candidates: [Phrase] = []
    var tentative = false

    static let unsure = Prediction()
    var phraseID: UUID? { candidates.first?.id }
    var text: String { candidates.first?.text ?? "不確定" }
}

extension Prediction {
    private enum CodingKeys: String, CodingKey { case candidates, tentative, phraseID, text }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tentative = try container.decodeIfPresent(Bool.self, forKey: .tentative) ?? false
        if let candidates = try container.decodeIfPresent([Phrase].self, forKey: .candidates) {
            self.candidates = candidates
        } else if let id = try container.decodeIfPresent(UUID.self, forKey: .phraseID) {
            // Older rounds saved only the top phrase.
            candidates = [Phrase(id: id, text: try container.decode(String.self, forKey: .text))]
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(candidates, forKey: .candidates)
        try container.encode(tentative, forKey: .tentative)
    }
}

struct ModelBundle: Codable {
    /// Raise when scoring changes; a saved model of another version is retrained from the stored takes.
    static let currentVersion = 3
    var version = currentVersion
    var id = UUID()
    var trainedAt = Date()
    let phrases: [Phrase]
    let trainingIDs: [UUID]
    let classifier: MotionClassifier

    static func train(dataset: Dataset, store: DatasetStore) throws -> Self {
        let takes = dataset.trainingTakes
        let examples = try loadExamples(takes, store: store)
        let phraseIDs = Set(examples.compactMap(\.label))
        guard phraseIDs.count >= 2 else {
            throw PrototypeError.message("至少要有兩句各錄過一次才能訓練。")
        }
        return ModelBundle(phrases: dataset.phrases.filter { phraseIDs.contains($0.id) },
                           trainingIDs: takes.map(\.id), classifier: MotionClassifier(examples))
    }

    static func loadExamples(_ takes: [Take], store: DatasetStore) throws -> [Example] {
        try takes.map { take in
            guard let trace = Trace(try store.readMotion(take.id)) else {
                throw PrototypeError.message("有一筆訓練錄製不完整，請重錄該筆。")
            }
            return Example(label: take.confirmedPhraseID ?? take.phraseID, slotIndex: take.slotIndex, trace: trace, control: take.control)
        }
    }

    private enum CodingKeys: String, CodingKey { case version, id, trainedAt, phrases, trainingIDs, classifier }

    /// The version is checked first: an older classifier's stored traces do not fit the current shape.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else { throw PrototypeError.message("模型版本已過期。") }
        id = try container.decode(UUID.self, forKey: .id)
        trainedAt = try container.decode(Date.self, forKey: .trainedAt)
        phrases = try container.decode([Phrase].self, forKey: .phrases)
        trainingIDs = try container.decode([UUID].self, forKey: .trainingIDs)
        classifier = try container.decode(MotionClassifier.self, forKey: .classifier)
    }

    init(phrases: [Phrase], trainingIDs: [UUID], classifier: MotionClassifier) {
        self.phrases = phrases
        self.trainingIDs = trainingIDs
        self.classifier = classifier
    }

    func predict(_ trace: Trace?) -> Prediction {
        guard let trace, let match = classifier.match(trace) else { return .unsure }
        let candidates = match.ranked.compactMap { id in phrases.first { $0.id == id } }
        return candidates.isEmpty ? .unsure : Prediction(candidates: candidates, tentative: match.tentative)
    }
}

struct Example: Codable {
    let label: UUID?
    let slotIndex: Int?
    let trace: Trace
    var control: Control? = nil
}

struct MotionClassifier: Codable {
    static let candidateLimit = 3
    /// A phrase scores the mean distance to its nearest few takes, so one lucky take decides less.
    static let nearestPerPhrase = 2

    struct Calibration: Codable {
        let typicalDistance: Double
        let minimumMagnitude: Double?
        let maximumMagnitude: Double?
    }

    struct Match {
        let ranked: [UUID]
        var tentative = false
    }

    let examples: [Example]
    private let shapes: [Shape]
    /// Ranks accepted takes together with the DTW scores; nil with fewer than two phrases.
    private let ridge: PhraseRidge?
    let maxDistance: Double
    let calibration: Calibration

    private enum CodingKeys: String, CodingKey { case examples }

    /// Only the examples are stored; everything else is rebuilt from them.
    init(from decoder: Decoder) throws {
        self.init(try decoder.container(keyedBy: CodingKeys.self).decode([Example].self, forKey: .examples))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(examples, forKey: .examples)
    }

    init(_ examples: [Example]) {
        self.examples = examples
        shapes = examples.map(\.trace.shape)
        let phrases = examples.filter { $0.label != nil }
        let phraseShapes = zip(examples, shapes).filter { $0.0.label != nil }.map(\.1)
        ridge = PhraseRidge(shapes: phraseShapes, labels: phrases.compactMap(\.label))
        let ownDistances = phrases.indices.compactMap { index -> Double? in
            let query = phrases[index]
            return phrases.indices.lazy
                .filter { phrases[$0].label == query.label && phrases[$0].slotIndex != query.slotIndex }
                .map { phraseShapes[index].distance(to: phraseShapes[$0]) }
                .min()
        }.sorted()
        let percentileIndex = Int((Double(max(0, ownDistances.count - 1)) * 0.85).rounded(.up))
        let typicalDistance = ownDistances.isEmpty ? 0.9 : ownDistances[percentileIndex]
        maxDistance = max(0.45, typicalDistance * 1.55)

        let magnitudes = phrases.map { $0.trace.magnitude }.sorted()
        let idle = examples.filter { $0.control == .idle }.map { $0.trace.magnitude }.sorted()
        let head = examples.filter { $0.control == .head }.map { $0.trace.magnitude }.min()
        // Learn a motion range only where controls and phrases are separated in the training set.
        // The idle bound uses the typical idle take and the quietest phrases, so one restless idle take cannot remove it.
        let typicalIdle = idle.isEmpty ? nil : idle[idle.count / 2]
        let quietPhrase = magnitudes.isEmpty ? nil : magnitudes[magnitudes.count / 20] // 5th percentile
        let minimum = typicalIdle.flatMap { idle in
            quietPhrase.flatMap { $0 > idle ? ($0 + idle) / 2 : nil }
        }
        let maximum = head.flatMap { head in
            magnitudes.max().flatMap { $0 < head ? ($0 + head) / 2 : nil }
        }
        calibration = Calibration(typicalDistance: typicalDistance, minimumMagnitude: minimum, maximumMagnitude: maximum)
    }

    func match(_ trace: Trace) -> Match? {
        let magnitude = trace.magnitude
        guard magnitude >= (calibration.minimumMagnitude ?? 0),
              magnitude <= (calibration.maximumMagnitude ?? .infinity) else { return nil }

        let shape = trace.shape
        var distancesByPhrase: [UUID: [Double]] = [:]
        var nearestControl = Double.infinity
        for (example, exampleShape) in zip(examples, shapes) {
            let distance = shape.distance(to: exampleShape)
            if let label = example.label {
                distancesByPhrase[label, default: []].append(distance)
            } else {
                if example.control == .idle && calibration.minimumMagnitude != nil { continue }
                if example.control == .head && calibration.maximumMagnitude != nil { continue }
                nearestControl = min(nearestControl, distance)
            }
        }
        let scores = distancesByPhrase.mapValues { distances in
            let nearest = distances.sorted().prefix(Self.nearestPerPhrase)
            return nearest.reduce(0, +) / Double(nearest.count)
        }
        let ranked = scores.sorted {
            $0.value == $1.value ? $0.key.uuidString < $1.key.uuidString : $0.value < $1.value
        }
        let accepted = ranked.prefix { $0.value <= maxDistance && $0.value < nearestControl }
        guard let best = accepted.first else { return nil }
        let close = ranked.dropFirst().first.map { $0.value <= best.value * 1.12 + 0.002 } ?? false
        // Only phrases that pass the gates are candidates; the ridge only reorders them.
        let gated = Set(accepted.map(\.key))
        let order = ridge.map { fused($0, shape: shape, distances: scores).filter(gated.contains) } ?? accepted.map(\.key)
        return Match(ranked: Array(order.prefix(Self.candidateLimit)),
                     tentative: close || best.value > calibration.typicalDistance || order.first != best.key)
    }

    /// Orders all phrases by the equal-weight sum of standardized ridge scores and standardized negative DTW scores.
    private func fused(_ ridge: PhraseRidge, shape: Shape, distances: [UUID: Double]) -> [UUID] {
        func standardized(_ values: [Double]) -> [Double] {
            let mean = values.reduce(0, +) / Double(values.count)
            let spread = (values.reduce(0) { $0 + pow($1 - mean, 2) } / Double(values.count)).squareRoot()
            return values.map { ($0 - mean) / (spread > 0 ? spread : 1) }
        }
        let learned = standardized(ridge.scores(shape))
        let warped = standardized(ridge.classes.map { distances[$0] ?? 0 })
        let combined = zip(learned, warped).map { 0.5 * $0 - 0.5 * $1 }
        return ridge.classes.indices.sorted { combined[$0] == combined[$1] ? $0 < $1 : combined[$0] > combined[$1] }
            .map { ridge.classes[$0] }
    }
}

struct Trace: Codable {
    private static let steps = 64
    private static let channels = 6
    private static let scale = [0.10, 0.10, 0.10, 0.015, 0.015, 0.015]
    private let values: [Double]

    private init(values: [Double]) { self.values = values }

    var magnitude: Double { Self.rms(values) }

    /// The motion shape compared between takes.
    var shape: Shape {
        let radius = 11
        let centered = values.indices.map { index in
            let step = index / Self.channels
            let channel = index % Self.channels
            let window = max(0, step - radius)...min(Self.steps - 1, step + radius)
            let mean = window.reduce(0.0) { $0 + values[$1 * Self.channels + channel] } / Double(window.count)
            // Remove slower drift before comparing motion shape.
            return values[index] - mean
        }
        let amplitude = max(0.025, Self.rms(centered))
        // Give every channel unit spread so a strong rotation channel does not hide subtle jaw motion.
        let position = Self.unitSpread(centered.map { $0 / amplitude })
        // Velocity channels: central differences, one-sided at the ends.
        let velocity = Self.unitSpread(position.indices.map { index in
            let step = index / Self.channels
            let before = index - (step > 0 ? Self.channels : 0)
            let after = index + (step < Self.steps - 1 ? Self.channels : 0)
            return (position[after] - position[before]) / Double((after - before) / Self.channels)
        })
        let values = (0..<Self.steps).flatMap { step in
            position[(step * Self.channels)..<((step + 1) * Self.channels)] + velocity[(step * Self.channels)..<((step + 1) * Self.channels)]
        }
        // Mouthing shows most in rotation about Y and Z, so those channels count more.
        // Each 12-value step holds six motion then six velocity channels; both halves get the same weights.
        let weights = [1, 1.5, 1.5, 1, 1, 1.0]
        return Shape(values: values.enumerated().map { $1 * weights[$0 % Self.channels] }, channels: 2 * Self.channels)
    }

    private static func unitSpread(_ values: [Double]) -> [Double] {
        var result = values
        for channel in 0..<channels {
            let indices = Array(stride(from: channel, to: values.count, by: channels))
            let mean = indices.reduce(0.0) { $0 + values[$1] } / Double(steps)
            let spread = max(0.05, (indices.reduce(0.0) { $0 + pow(values[$1] - mean, 2) } / Double(steps)).squareRoot())
            for index in indices { result[index] = (values[index] - mean) / spread }
        }
        return result
    }

    private static func rms(_ values: [Double]) -> Double {
        (values.reduce(0.0) { $0 + $1 * $1 } / Double(values.count)).squareRoot()
    }

    init?(_ raw: [MotionSample]) {
        guard raw.count >= 8, let first = raw.first, let last = raw.last,
              last.timestamp - first.timestamp >= 0.35 else { return nil }
        var previous = first.timestamp
        for sample in raw.dropFirst() {
            let gap = sample.timestamp - previous
            guard gap > 0, gap <= 0.25 else { return nil }
            previous = sample.timestamp
        }
        let pad = min(0.08, (last.timestamp - first.timestamp) * 0.06)
        let start = first.timestamp + pad
        let end = last.timestamp - pad
        let rows = raw.map(\.values)
        var resampled = [Double]()
        var right = 1
        for step in 0..<Self.steps {
            let time = start + (end - start) * Double(step) / Double(Self.steps - 1)
            while right < raw.count - 1 && raw[right].timestamp < time { right += 1 }
            let fraction = (time - raw[right - 1].timestamp) / (raw[right].timestamp - raw[right - 1].timestamp)
            for channel in 0..<Self.channels {
                let a = rows[right - 1][channel]
                let b = rows[right][channel]
                resampled.append((a + (b - a) * fraction) / Self.scale[channel])
            }
        }
        var centered = resampled
        for channel in 0..<Self.channels {
            let indices = stride(from: channel, to: resampled.count, by: Self.channels)
            let mean = indices.reduce(0.0) { $0 + resampled[$1] } / Double(Self.steps)
            for index in indices {
                let left = max(channel, index - Self.channels)
                let right = min(channel + (Self.steps - 1) * Self.channels, index + Self.channels)
                centered[index] = (resampled[left] + 2 * resampled[index] + resampled[right]) / 4 - mean
            }
        }
        values = centered
    }
}

/// A take's normalized motion, step-major.
struct Shape {
    let values: [Double]
    let channels: Int
    var steps: Int { values.count / channels }

    subscript(step: Int, channel: Int) -> Double { values[step * channels + channel] }

    func distance(to other: Shape) -> Double {
        // Banded dynamic time warping compensates for uneven speaking or mouthing speed.
        let n = steps
        let width = 14
        let penalty = 0.004
        var previous = [Double](repeating: .infinity, count: n + 1)
        previous[0] = 0
        for i in 1...n {
            var current = [Double](repeating: .infinity, count: n + 1)
            let a = (i - 1) * channels
            for j in max(1, i - width)...min(n, i + width) {
                let b = (j - 1) * channels
                var cost = 0.0
                for k in 0..<channels {
                    let delta = values[a + k] - other.values[b + k]
                    cost += delta * delta
                }
                current[j] = cost / Double(channels)
                    + min(previous[j - 1], min(previous[j], current[j - 1]) + penalty)
            }
            previous = current
        }
        return (previous[n] / Double(n)).squareRoot()
    }
}
