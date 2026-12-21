function cal = calibrateGreenMirrors(opts)
% calibrateGreenMirrors - the red calibration (calibratePiezoMirrors) for
% the GREEN mirrors (21 Dec 2026, the user: "I had a red calibration. can
% you create a green one"). Measures the real tilt per step of green1 and
% green2, separately for + and - moves, from the green spot on the camera
% in the focal plane of the f = 200 mm lens.
%
%   cal = calibrateGreenMirrors();
%   cal = calibrateGreenMirrors(struct('mirrors', {{'green1'}}, 'steps', 300));
%
% What it does, in order:
%   1. lasers: STED AOM off, green on (stedLasers; the STED source itself
%      is not touched);
%   2. connects green1 and green2 if the open mirror connection lacks them
%      (nothing moves);
%   3. calibratePiezoMirrors with the green mirrors: centreWith green2 first
%      puts the green spot in the camera middle, then each axis: cycles x
%      (+steps, frame, -steps, frame) -> px/step and urad/step for + and -;
%      then the spot is steered back to where it started;
%   4. the lasers back as they were (also after an error or Ctrl+C).
% Before running: close ThorCam and the Kinesis GUI, open the iris; the
% exposure is set automatically. Do not touch the mirrors while it runs.
% The STED mirrors never move. The setup json is NOT changed: the printed
% "uradPerStep" line is for you to copy into that mirror's json entry.
%
% Options: any calibratePiezoMirrors option (help calibratePiezoMirrors);
% the green defaults are
%   mirrors {'green1','green2'}, centreWith 'green2' (the mirror that
%   centres; '' = start where the spot is), steps 500, cycles 5, live true,
%   outDir 'C:\lab\piezoMirrorCalibration' (each run: outDir\<time>\),
% plus  lasers true (false = leave the lasers as they are), settle_s_laser 1
%   (wait after switching), lasersObj [] (tests: struct with set, isOn).
%
% See also calibratePiezoMirrors, stedLasers, alignGreenOnRed.

if nargin < 1 || isempty(opts), opts = struct(); end
o = struct('mirrors', {{'green1', 'green2'}}, 'centreWith', 'green2', 'lasers', true, ...
    'settle_s_laser', 1, 'lasersObj', [], 'json', PiezoMirrorGui.DEFAULT_JSON);
fn = fieldnames(opts);
for k = 1:numel(fn), o.(fn{k}) = opts.(fn{k}); end
mir = cellstr(o.mirrors);
if ~all(startsWith(lower(mir), 'green')) || (~isempty(o.centreWith) && ~startsWith(lower(o.centreWith), 'green'))
    error('calibrateGreenMirrors:opts', 'Green mirrors only (green1, green2) - for the STED mirrors use calibratePiezoMirrors.');
end

% ---- the green mirrors in the connection (reconnect, nothing moves) ----
need = unique([mir(:)', cellstr(o.centreWith)], 'stable');
need = need(~cellfun(@isempty, need));
inst = PiezoMirrors.getInstanceIfExists();
if isempty(inst)
    PiezoMirrors.init(o.json, need);
else
    have = cellfun(@(mm) mm.name, inst.mirrors, 'UniformOutput', false);
    if ~all(ismember(lower(need), lower(have)))
        want = unique([have(:)', need], 'stable');
        fprintf('The open mirror connection has %s: reconnecting with %s (nothing moves)\n', ...
            strjoin(have, ', '), strjoin(want, ', '));
        PiezoMirrors.close();
        PiezoMirrors.init(o.json, want);
    end
end

% ---- lasers: green on, STED AOM off; back as they were at the end ----
if o.lasers
    if isempty(o.lasersObj), L = stedLasers(); else, L = o.lasersObj; end
    was = struct('green', L.isOn('green'), 'sted', L.isOn('sted'));
    laserCleanup = onCleanup(@() putBack(L, was)); %#ok<NASGU>
    fprintf('calibrateGreenMirrors: STED AOM off, green laser on ...\n');
    L.set('sted', false);
    L.set('green', true);
    pause(o.settle_s_laser);
end

% ---- the red calibration, with the green mirrors ----
c = rmfield(o, {'lasers', 'settle_s_laser', 'lasersObj'});
c.mirrors = mir;
fprintf('calibrateGreenMirrors: calibrating %s (centred first with %s)\n', strjoin(mir, ', '), ...
    ifelse(isempty(o.centreWith), 'nothing', o.centreWith));
cal = calibratePiezoMirrors(c);
end

function putBack(L, was)
try
    L.set('green', was.green); L.set('sted', was.sted);
    fprintf('calibrateGreenMirrors: lasers back as they were (green %d, STED AOM %d)\n', was.green, was.sted);
catch e
    fprintf(2, 'calibrateGreenMirrors: could not put the lasers back: %s\n', e.message);
end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end
