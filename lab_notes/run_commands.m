%% run_commands.m - how to start every tool Claude wrote for Setup 4 (as of 17 Dec 2026)
% Run ONE line at a time: select it and press F9. This file stops right here
% if it is run as a whole, because many of these lines move mirrors.
return

%% ---------- path (once per MATLAB session) ----------
addpath('C:\lab\NV_LAB\src\Physical\PiezoMirrors')
addpath('C:\lab\NV_LAB\src\Physical\SLM')

%% ---------- mirror GUI ----------
PiezoMirrorGui                                    % STED mirrors + camera window
PiezoMirrorGui([], 'green', [], false)            % green mirrors, no camera
PiezoMirrorGui([], {'sted', 'green'}, [], false)  % both groups
saveMirrorPositions('before bead scan')           % save the STED mirror counters, with a label
saveMirrorPositions('x', 'green')                 % the same for the green mirrors

%% ---------- lasers (switch from code) ----------
L = stedLasers();  L.set('green', true);  L.set('sted', false);   % green on, STED AOM off
L.isOn('sted')

%% ========== STED: scans of the gold bead ==========
% THE scan-based STED alignment = alignStedLine (line scans at 2 z planes,
% sted2 at plane A, sted1 at plane B, Go / Back / Stay questions).
% The 2 Dec version (restored 17 Dec). Since 17 Dec it never throws out a
% line for being bright, and it measures a BRIGHT bead too (beadKind 'auto':
% the first xy scan decides shadow or bright). Bead on 17 Dec 07:51:
% x 3324.93, y 734.28. Run once first:
%   clear alignStedLine lineSymmetry LineAlignView
res = alignStedLine(struct('zPlanes', [4905.8 4907.3], 'centre', [3324.93 734.28]));
res = alignStedLine(struct('zPlanes', [4905.8 4907.3], 'centre', [3324.93 734.28], 'axes', 'x'));  % x only
res = alignStedLine(struct('zPlanes', [4905.8 4907.3], 'centre', [3324.93 734.28], 'beadKind', 'bright'));  % force bright

% NEW 17 Dec: alignStedTilt - xy scan for the middle, then yz scans while
% ONE mirror (sted1, closer to the sample) walks + to the symmetry edge, -
% to the other edge, then to the best point steered by scans (asks first);
% then xy + the same with xz; rounds until both are >= 0.95 symmetry.
% Every xz/yz scan re-centres the next on the bead. Bright bead only.
res = alignStedTilt(struct('centre', [3324.93 734.28], 'z', 4906.5));
res = alignStedTilt(struct('centre', [3324.93 734.28], 'z', 4906.5, 'axes', 'x'));          % xz only
res = alignStedTilt(struct('centre', [3324.93 734.28], 'z', 4906.5, 'mirror', 'sted2'));    % the other mirror
% just measure a saved xz / yz scan (symmetry 1 = straight, lean in um per um z):
S = load('image_20261216_204304.mat'); r = S.myStruct.imageScanResult; q = tiltSymmetry(r.mData, r.mFirstAxis, r.mSecondAxis)
res = alignStedBead(struct('zPlanes', [4905.8 4907.3], 'centre', [3324.19 734.00]));  % older: xy scans, one mirror per plane
res = centreStedBead(struct('zPlanes', [4905.8 4907.3], 'centre', [3324.19 734.00])); % bead to the middle of its shadow circle
res = maximizeStedBead();                                    % raise the counts at where the stage is now
res = maximizeStedBead(struct('point', [3324.19 734.00 4906.55]));
q   = scanBeadArrow(4906.55, [3324.19 734.00]);              % one fine xy scan + the bead arrow
q   = scanBeadArrow(4906.55, [3324.19 734.00], 2.4, 31);     % finer
res = walkMaxCounts(struct('laser', 'sted'));                % counts walk: sted2 walks, sted1 brings the bead back (offline-tested only)
StedAlignApp                                                 % YOUR app: fits xz/yz scans -> bold WHAT TO DO move

%% ========== STED: camera / iris ==========
res = alignStedBeam();                        % full camera/iris alignment
res = alignStedBeam(struct('maxRounds', 8));
aligned = checkStedAlignment();               % check only, moves back, nothing changed
res = sweepAxis('x');                         % one axis by its edges, asks where to go
res = sweepAxis('xy', struct('mode', 'check'));
res = alignLaser();                           % older automatic alignment
res = findSpot('sted2', 'x');                 % look for the beam when the camera sees none
res = steerMirrorToSpot('sted2');             % back to where the spot was (x)
res = steerMirrorToSpot('sted2', [], struct('axes', 'xy'));
cal = calibratePiezoMirrors();                % tilt per step, sted1 + sted2
res = stepSizeStudy();                        % tilt per step vs step size
res = checkStepTable();                       % do round trips come back?
ok  = quickTestMirrors();                     % few-minute check of camera + mirrors
res = optimizeWithScans();                    % brightness in the main GUI's scan

%% ========== GREEN (green mirrors only, never STED) ==========
res = greenTwoZScan(struct('zPoints', [4905.3 4905.9]));                          % xy + x/y lines at 2 z, NO moves
res = greenTwoZScan(struct('zPoints', [4905.3 4905.9], 'centre', [3324.21 733.09]));
res = alignGreenLine(struct('zFocus', 4905.0, 'zPlanes', [4904.5 4905.5], ...
      'knownDir', struct('green1', 1, 'green2', 1)));                            % knownDir is required (+1 / -1)
res = walkMaxCounts(struct('laser', 'green'));                                   % counts walk, green1 walks (offline-tested only)

%% ========== SLM donut search (STED on, green off, stage on the bead) ==========
% First close the SLM app, then start it from PowerShell with the MATLAB port:
%   C:\WC\SLM-control\.venv\Scripts\python.exe C:\lab\NV_LAB\src\Physical\SLM\slm_remote_launcher.py
% and press "Connect SLM" in it.
res = slmDonutSearch();                                                 % scans where the stage is now
res = slmDonutSearch(struct('centre', [3324.19 734.00], 'z', 4906.55));
s = SlmRemote();  s.getOffsets()                                        % read the SLM offsets (mm)
s.setOffsets(0.30, -1.40)                                               % set x, y (mm) by hand

%% ========== scan fault test (Time Tagger dead time on the stage input) ==========
tt  = getObjByName(TimeTaggerWrapper.NAME);
old = tt.getDeadtime('Stage - MCS2')
tt.setDeadtime('Stage - MCS2', 2e6)        % 2 us filter (lost on MATLAB restart)
tt.setDeadtime('Stage - MCS2', old)        % undo

%% ========== offline tests (no hardware; figures hidden) ==========
set(groot, 'DefaultFigureVisible', 'off');
testAlignStedLine; testAlignStedBead; testCentreStedBead; testMaximizeStedBead; testAlignStedBeam
testAlignGreenLine; testGreenTwoZScan; testWalkMaxCounts; testPiezoMirrorGui; testPiezoMirrorGuiGreen
testAlignLaser; testSweepAxis; testCalibratePiezoMirrors; testStepSizeStudy; testCheckStepTable; testFindSpot
testSlmDonutSearch
set(groot, 'DefaultFigureVisible', 'on');

% Git (branch sted): committed up to 6f3af91 (not pushed: 5196f36, 0643a59, 6f3af91).
% NOT committed: the SLM folder, greenTwoZScan, walkMaxCounts, centreStedBead,
% scanBeadArrow, beadArrow, greenRingCentre, and the edits to alignStedLine,
% alignGreenLine, maximizeStedBead, PiezoMirrorGui, StedAlignApp and the views.
