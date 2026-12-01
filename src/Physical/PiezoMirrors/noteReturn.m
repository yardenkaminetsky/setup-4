function serious = noteReturn(ret, tol_px, what)
% noteReturn - say how far a camera-guided return (a steerMirrorToSpot
% result) ended from its target, for calibratePiezoMirrors, stepSizeStudy
% and checkStepTable.
%   within tol_px          nothing printed
%   up to NOTE_PX (2 px)   a plain comment: centroid noise and the uneven
%                          + / - steps make the last fraction of a pixel
%                          hard to hit; the measurement is fine
%   more, or no spot       printed in red: a real problem
% serious = true only in the red case.

NOTE_PX = 2;
if nargin < 3, what = 'the start'; end
d = ret.finalDist_px;
serious = ~(isfinite(d) && d <= NOTE_PX);
if ret.ok || (isfinite(d) && d <= tol_px), return; end
if serious
    fprintf(2, '   NOT RETURNED: %s (%.2f px from %s)\n', ret.reason, d, what);
else
    fprintf('   note: back within %.2f px of %s (aimed for %.2g px) - fine\n', d, what, tol_px);
end
end
