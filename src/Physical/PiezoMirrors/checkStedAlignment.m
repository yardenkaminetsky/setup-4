function [aligned, res] = checkStedAlignment(opts)
% checkStedAlignment - is the STED beam aligned through the iris? Scans
% each axis of sted2 once, exactly as alignStedBeam does (to the point
% 30% dimmer on one side, across to the same point on the other side,
% analysis A: the middle between the edges), but then goes back to where
% it was instead of to the middle - nothing is changed. sted1 does not move.
%
%   aligned = checkStedAlignment();
%   [aligned, res] = checkStedAlignment();
%
% It says ALIGNED when, on both axes, the middle is within 5% of the
% edge-to-edge distance from where the mirror is (the same limit at which
% alignStedBeam stops), and the spot is within 2 px of the camera centre.
% Otherwise NOT YET ALIGNED, with which axis, how far (px and steps) and
% how much brighter the spot would be at the middle. The verdict is shown
% in the live window and printed; at the end the brightness is measured
% again to show that the mirrors went back.
%
% Options: any sweepAxis option (help sweepAxis), e.g. doneFrac (0.05),
% checkCentre_px (2). Saved in C:\lab\piezoMirrorCalibration\stedCheck_<time>.

if nargin < 1 || isempty(opts), opts = struct(); end
o = struct('mode', 'check', 'ask', false, 'useFit', 'A', 'withB', false, 'scanFrac', 0, ...
    'centreFirst', false, 'doneFrac', 0.05, 'checkCentre_px', 2, 'plot', false);
fn = fieldnames(opts);
for k = 1:numel(fn), o.(fn{k}) = opts.(fn{k}); end
res = sweepAxis('xy', o);
aligned = res.aligned;
end
