function res = alignStedBeam(opts)
% alignStedBeam - align the STED beam through the iris automatically, the
% way it is done by hand: one axis at a time, find where the spot is 15%
% dimmer on each side (edgeDrop 0.15: 85% of the light left) and go to the middle. Rounds of sted2 x and sted2 y
% in turn (x, y, x, y, ...); after each, sted1 puts the spot back in the
% middle of the camera. No questions: it goes to analysis A's middle.
%
%   res = alignStedBeam();
%   res = alignStedBeam(struct('maxRounds', 8));
%   res = alignStedBeam(struct('greenTol_px', 3));     % allow the green 3 px off
%   res = alignStedBeam(struct('greenFirst', false));  % skip the green check
% Then, to verify:  checkStedAlignment
%
% First, the green laser: the STED AOM goes off and the green laser on; the
% spot must be green (its green camera pixels at least greenMinRatio = 2x
% its red / blue ones, so the red STED spot is never taken for it) and
% within greenTol_px (2 px) of the camera centre, where sted1 puts the STED
% spot. If not: the green stays on and the camera live (in colour) so you
% can fix it by hand; press "Check green again" to check again - right ->
% the alignment goes on; STOP -> no alignment, nothing moves. Also no
% alignment if no green spot is seen or the lasers cannot be switched.
% Then green off, STED AOM on, and the rounds start.
% After aligning: STED AOM off and green on once more, and it says how far
% apart the centres of the green and the STED spot are (px, x and y).
% At the end the green laser is off and the STED AOM as it was. The lasers
% are the setup json's 'Green Laser' and 'STED Laser' (stedLasers; only the
% STED AOM switch is used, not the STED source); if the lab setup is not
% loaded in this MATLAB, they are started from the json.
%
% One round (one axis of sted2), shown in words in the live window:
%   1. brightness at the start
%   2. sted2 steps + until the spot is 30% below the best (small steps near
%      the edge, so it does not go further)
%   3. sted2 steps - across to the same point on the other side (big steps
%      on the top, small near the edge); every step recorded
%   4. A: brightness against the spot's position, fitted; the middle between
%      the edges. sted2 goes there (guided by the camera). If it is darker
%      there than at the start of the round, sted2 goes back.
%   5. sted1 re-centres the spot on the camera
%   6. brightness after the round
%
% When it stops: when in the last x round and the last y round the middle
% was within doneFrac = 5% of the edge-to-edge distance from where the round
% started (the move was small) - or after maxRounds (20; 12 until 2 Dec 2026). (It was 10% until
% 2 Dec 2026: on 30 Nov the x rounds found the middle 35%, 26%, 17% and then
% ~7% away and gained +25, +4, +2.3 and +0.3%; y was 13% away and gained
% +0.8%. The user set 5% on 2 Dec 2026.) A round that makes the spot brighter
% by less than minGain (1%) counts as "not brighter" in the printout.
%
% STOP / Esc / closing the window: stops at once, the mirrors stay where
% they are. Finish now: finishes the current round, then stops.
% Options: any sweepAxis option (help sweepAxis), e.g. maxRounds, doneFrac,
% edgeDrop, exposure_ms, outDir. Saved in
% C:\lab\piezoMirrorCalibration\stedAlign_<time>: green.png (the green
% spot first), round<k>.mat / .png, green_after.png, summary.txt.

if nargin < 1 || isempty(opts), opts = struct(); end
o = struct('ask', false, 'useFit', 'A', 'withB', false, 'scanFrac', 0, 'maxRounds', 20, ...
    'minGain', 0.01, 'doneFrac', 0.05, 'edgeDrop', 0.15, 'plot', false, 'greenFirst', true, 'greenTol_px', 2, 'greenAfter', true);
fn = fieldnames(opts);
for k = 1:numel(fn), o.(fn{k}) = opts.(fn{k}); end
res = sweepAxis('xy', o);
end
