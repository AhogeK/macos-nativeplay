/// FEC/decoder events that must reset interpolation endpoints.
///
/// chiaki reports `recovered` for an ordinary FEC reference recovery that did not actually lose
/// a frame (`framesLost == 0`): that is normal transport operation and resetting interpolation
/// history on it would discard good endpoints many times per minute. Only real frame loss
/// invalidates the previous frame.
public func shouldSignalDiscontinuity(framesLost: Int32, recovered: Bool) -> Bool {
    framesLost > 0
}
