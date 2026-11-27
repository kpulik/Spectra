import Foundation

/// Finds a small top-N without sorting the entire population.
///
/// Spectra needs only a few top consumers, but it computes them across several metrics after
/// each process sample. Maintaining a bounded ordered result changes that work from sorting
/// every process to comparing each process against at most the requested number of results.
public enum TopRanker {
    public static func highest<Element>(
        in elements: [Element], limit: Int, score: (Element) -> Double?
    ) -> [Element] {
        guard limit > 0 else { return [] }
        var ranked: [(element: Element, score: Double)] = []
        ranked.reserveCapacity(limit)

        for element in elements {
            guard let value = score(element) else { continue }
            if ranked.count == limit, let last = ranked.last, value <= last.score { continue }
            let index = ranked.firstIndex { value > $0.score } ?? ranked.endIndex
            ranked.insert((element, value), at: index)
            if ranked.count > limit { ranked.removeLast() }
        }
        return ranked.map(\.element)
    }
}
