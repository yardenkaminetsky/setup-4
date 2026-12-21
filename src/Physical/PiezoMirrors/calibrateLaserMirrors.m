function cal = calibrateLaserMirrors(laser, opts)
% calibrateLaserMirrors - the general mirror calibration for one laser
% (21 Dec 2026): switches to that laser, connects its two mirrors and runs
% calibratePiezoMirrors on them (real tilt per step, + and - moves, from the
% spot on the camera in the focal plane of the f = 200 mm lens), then puts
% the lasers back as they were (also after an error or Ctrl+C).
% calibrateRedMirrors and calibrateGreenMirrors call it.
%
%   cal = calibrateLaserMirrors('red');      % sted1, sted2 (STED AOM on, green off)
%   cal = calibrateLaserMirrors('green');    % green1, green2 (green on, STED AOM off)
%   cal = calibrateLaserMirrors('green', struct('mirrors', {{'green1'}}, 'steps', 300));
%
%           red ('sted')          green
% mirrors   {'sted1','sted2'}     {'green1','green2'}
% centreWith 'sted1'              'green2'     (centres the spot first; '' = no)
% on / off  STED AOM / green      green / STED AOM   (the STED source is never touched)
% Only that laser's mirrors may be given; the other laser's never move.
% Options: any calibratePiezoMirrors option (steps 500, cycles 5, settle_s,
%   nAvg, exposure_ms, focal_mm, returnToStart, live, plot, outDir, ...), plus
%   lasers true (false = leave the lasers as they are), settle_s_laser 1
%   (wait after switching), lasersObj [] (tests: struct with set, isOn).
% The setup json is NOT changed: copy the printed "uradPerStep" line yourself.
%
% See also calibratePiezoMirrors, calibrateRedMirrors, calibrateGreenMirrors, stedLasers.

if nargin < 2 || isempty(opts), opts = struct(); end
switch lower(char(laser))
    case {'green'}
        grp = 'green'; mir0 = {'green1', 'green2'}; cen0 = 'green2'; on = 'green'; off = 'sted';
    case {'red', 'sted'}
        grp = 'sted'; mir0 = {'sted1', 'sted2'}; cen0 = 'sted1'; on = 'sted'; off = 'green';
    otherwise
        error('calibrateLaserMirrors:laser', 'laser: ''red'' (STED) or ''green''.');
end
o = struct('mirrors', {mir0}, 'centreWith', cen0, 'lasers', true, ...
    'settle_s_laser', 1, 'lasersObj', [], 'json', PiezoMirrorGui.DEFAULT_JSON);
fn = fieldnames(opts);
for k = 1:numel(fn), o.(fn{k}) = opts.(fn{k}); end
mir = cellstr(o.mirrors);
if ~all(startsWith(lower(mir), grp)) || (~isempty(o.centreWith) && ~startsWith(lower(o.centreWith), grp))
    error('calibrateLaserMirrors:opts', 'The %s calibration moves only the %s mirrors (%s).', laser, grp, strjoin(mir0, ', '));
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
    fprintf('calibrateLaserMirrors: %s off, %s on ...\n', off, on);
    L.set(off, false);
    L.set(on, true);
    pause(o.settle_s_laser);
end

% ---- the red calibration, with the green mirrors ----
c = rmfield(o, {'lasers', 'settle_s_laser', 'lasersObj'});
c.mirrors = mir;
fprintf('calibrateLaserMirrors: calibrating %s (centred first with %s)\n', strjoin(mir, ', '), ...
    ifelse(isempty(o.centreWith), 'nothing', o.centreWith));
cal = calibratePiezoMirrors(c);
end

function putBack(L, was)
try
    L.set('green', was.green); L.set('sted', was.sted);
    fprintf('calibrateLaserMirrors: lasers back as they were (green %d, STED AOM %d)\n', was.green, was.sted);
catch e
    fprintf(2, 'calibrateLaserMirrors: could not put the lasers back: %s\n', e.message);
end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end
