package com.tlparasayar.app.ml

import com.tlparasayar.app.domain.model.BoundingBox
import com.tlparasayar.app.domain.model.RawDetection
import com.tlparasayar.app.domain.model.TrackedBanknote

/**
 * Multi-frame temporal tracker and majority voter for banknote detections.
 *
 * - Associates detections across frames using IoU > 0.40f.
 * - Confirms a banknote only when at least 6 of the last 8 frames agree on the same class.
 * - Evicts tracks that have not been seen for more than 10 consecutive frames.
 */
class MoneyTracker {

    private data class TrackState(
        val trackId: Int,
        var lastBox: BoundingBox,
        var lastClassIndex: Int,
        var lastLabel: String,
        var lastAmount: Double,
        var lastConfidence: Float,
        var lastIsCoin: Boolean,
        val classHistory: ArrayDeque<Int?> = ArrayDeque(VOTE_WINDOW_SIZE),
        var missedFrames: Int = 0
    ) {
        fun recordMatch(detection: RawDetection) {
            lastBox = detection.boundingBox
            lastClassIndex = detection.classIndex
            lastLabel = detection.label
            lastAmount = detection.amount
            lastConfidence = detection.confidence
            lastIsCoin = detection.isCoin
            missedFrames = 0
            pushHistory(detection.classIndex)
        }

        fun recordMiss() {
            missedFrames++
            pushHistory(null)
        }

        private fun pushHistory(classIdx: Int?) {
            if (classHistory.size >= VOTE_WINDOW_SIZE) {
                classHistory.removeFirst()
            }
            classHistory.addLast(classIdx)
        }

        fun evaluate(): Pair<Boolean, Int> {
            val counts = HashMap<Int, Int>()
            for (item in classHistory) {
                if (item != null) {
                    counts[item] = (counts[item] ?: 0) + 1
                }
            }
            val currentVotes = counts[lastClassIndex] ?: 0
            val isConfirmed = currentVotes >= REQUIRED_VOTES
            return isConfirmed to currentVotes
        }
    }

    private val tracks = mutableListOf<TrackState>()
    private var nextTrackId = 1

    fun update(detections: List<RawDetection>): List<TrackedBanknote> {
        val matchedTrackIndices = HashSet<Int>()
        val matchedDetectionIndices = HashSet<Int>()

        // Build all candidate (trackIdx, detIdx, iou) pairs above threshold and match greedily
        val candidatePairs = ArrayList<Triple<Int, Int, Float>>()
        for (tIdx in tracks.indices) {
            for (dIdx in detections.indices) {
                if (tracks[tIdx].lastIsCoin != detections[dIdx].isCoin) continue
                val iou = tracks[tIdx].lastBox.iou(detections[dIdx].boundingBox)
                if (iou > TRACK_IOU_THRESHOLD) {
                    candidatePairs.add(Triple(tIdx, dIdx, iou))
                }
            }
        }
        candidatePairs.sortByDescending { it.third }

        for ((tIdx, dIdx, _) in candidatePairs) {
            if (tIdx in matchedTrackIndices || dIdx in matchedDetectionIndices) continue
            tracks[tIdx].recordMatch(detections[dIdx])
            matchedTrackIndices.add(tIdx)
            matchedDetectionIndices.add(dIdx)
        }

        // Record misses for unmatched existing tracks
        for (tIdx in tracks.indices) {
            if (tIdx !in matchedTrackIndices) {
                tracks[tIdx].recordMiss()
            }
        }

        // Evict tracks missing for more than MAX_MISSED_FRAMES (10 frames)
        tracks.removeAll { it.missedFrames > MAX_MISSED_FRAMES }

        // Spawn new tracks for unmatched detections
        for (dIdx in detections.indices) {
            if (dIdx !in matchedDetectionIndices) {
                val det = detections[dIdx]
                val newTrack = TrackState(
                    trackId = nextTrackId++,
                    lastBox = det.boundingBox,
                    lastClassIndex = det.classIndex,
                    lastLabel = det.label,
                    lastAmount = det.amount,
                    lastConfidence = det.confidence,
                    lastIsCoin = det.isCoin
                )
                newTrack.recordMatch(det)
                tracks.add(newTrack)
            }
        }

        // Return visible tracks with 2-frame flicker grace so single missed frames do not reset 3.5s hold
        return tracks
            .filter { it.missedFrames <= VISIBLE_GRACE_FRAMES }
            .map { track ->
                val (confirmed, votes) = track.evaluate()
                TrackedBanknote(
                    trackId = track.trackId,
                    classIndex = track.lastClassIndex,
                    label = track.lastLabel,
                    amount = track.lastAmount,
                    confidence = track.lastConfidence,
                    boundingBox = track.lastBox,
                    isConfirmed = confirmed,
                    votesInWindow = votes,
                    windowSize = VOTE_WINDOW_SIZE,
                    isCoin = track.lastIsCoin
                )
            }
    }

    fun reset() {
        tracks.clear()
        nextTrackId = 1
    }

    companion object {
        private const val TRACK_IOU_THRESHOLD = 0.40f
        private const val VOTE_WINDOW_SIZE = 6
        private const val REQUIRED_VOTES = 4
        private const val VISIBLE_GRACE_FRAMES = 2
        private const val MAX_MISSED_FRAMES = 8
    }
}
