%% stedFunctionsGuide - all the STED (red) alignment functions, the green camera ones and the calibrations: what each does,
%% how to run it, and the options you can change.  (21 Dec 2026)
%
% This file only EXPLAINS. Every command is commented out, so running it does
% nothing. Copy a line into the Command Window to use it.
% Full details of any function:  help <name>   e.g.  help alignStedTilt
%
% HOW OPTIONS WORK (all of these functions):
%   res = alignStedTilt(struct('name1', value1, 'name2', value2));
%   Leave out an option = its default (shown below). A misspelt option name
%   gives an error ("Unknown option"), so nothing runs by mistake.
%
% MIRRORS: sted2 = far / upstream (changes the ANGLE in the objective),
%          sted1 = near the camera / sample side (mostly CENTRES the spot).
% Where results go: outDir, default 'C:\lab\piezoMirrorCalibration', one
%   folder per run (<name>_<date>_<time>) with pictures, csv and a summary.
% Start position: every run prints the mirror counter at the start and the
%   command to go back to it.
% Where am I now (read only, nothing moves):
%   stage = getObjByName(ClassMCS2.NAME); x = stage.Pos('x'); y = stage.Pos('y'); z = stage.Pos('z');
%
% Before changing a .m file and running again:  clear <functionName>

%% ======================= A. CAMERA (beam before the objective) =======================
% Camera behind the f = 200 mm lens / iris. Close ThorCam first.

%% alignStedBeam - the STED beam through the iris, the way it is done by hand
% One sted2 axis at a time: find where the spot gets 30% dimmer on each side,
% go to the middle; after each, sted1 puts the spot back in the camera middle.
% First checks that the green spot is at the camera centre.
res = alignStedBeam();
%   res = alignStedBeam(struct('maxRounds', 8));
% Options (it passes them to sweepAxis):
%   maxRounds 5      rounds of x, y, x, y ...
%   edgeDrop 0.15    an edge = this much dimmer than the best (0.15 = 85% of the light left)
%   edgeStep 100     step while walking to an edge; edgeMinStep 20
%   maxSteps 6000    furthest walk from the start
%   doneFrac 0.1     aligned when the middle moves less than this
%   minGain 0.02     brighter by more than this = improved
%   centreTol_px 0.5 how well sted1 must centre the spot
%   greenFirst true  check the green first; greenTol_px 2; greenMinRatio 2
%   exposure_ms []   [] = automatic; exposurePeak 0.5
%   ask true         ask before moving to the middle
%   outDir           where to save

%% checkStedAlignment - is the STED beam still aligned through the iris?
% Scans each sted2 axis once (like alignStedBeam) but does not change the alignment.
checkStedAlignment();
% Options: doneFrac 0.05, checkCentre_px 2, + any sweepAxis option.

%% sweepAxis - the engine of the two above, one axis or both
%   res = sweepAxis('x');                                     % asks where to go
%   res = sweepAxis('xy', struct('ask', false));
%   res = sweepAxis('xy', struct('mode', 'check'));
% Options: as alignStedBeam, plus sweepMirror 'sted2', centreMirror 'sted1',
%   target [] (camera centre), edgeBy 'brightness' ('both' = also ring symmetry),
%   firstDir +1, useFit 'B', withB true, greenAfter false.



%% ======================= B. SCANS ON A GOLD BEAD (through the objective) ==============
% Bright gold bead in the scan. They use the main GUI's stage and Time Tagger.
% Common options of all of them:
%   centre [x y] um, z um  - the bead (default: where the stage is / last run)
%   pixelTime 0.005 s      - time per pixel
%   fastScan false         - true = fast (continuous) scans, quicker but can fail
%   scanRetries 2          - a scan with zeros is taken again up to 2 times
%   autoSave []            - [] = the GUI's Auto-Save box; true / false to force
%   ask true               - ask before big moves (false = no questions)
%   live true              - the live window with the scans and buttons
%   settle_s 0.2           - wait after a mirror move
%   outDir                 - where to save

%% alignStedTilt - remove the TILT of the bead in xz / yz with ONE mirror
% xy scan -> yz and xz scans; the bead's "lean" (how much it tilts) is measured;
% the mirror walks one way, then the other, finds where the lean is 0 and asks.
% Buttons: Go / Go all / Back / Stay / Continue the search / Wrong way - turn around.
res = alignStedTilt(struct('centre', [3324.93 734.28], 'z', 4906.5));
%   res = alignStedTilt(struct('centre', [3324.93 734.28], 'z', 4906.5, 'axes', 'y'));  % yz only
% Options:
%   mirror 'sted1'       which mirror moves
%   axes 'yx'            'y' = yz only, 'x' = xz only, 'xy' = xz first
%   doneLean 0.005       aligned when |lean| is below this
%   maxRounds 4
%   step 200             mirror steps between scans in a pass
%   maxTravel 600        furthest from the start, each way (steps)
%   firstDir [1 -1]      first direction for [xz yz]
%   dimFrac 0.3          stop a pass when the bead is 30% as bright as at the start
%   leanPast 0.05        a pass ends this far past lean 0
%   points 25            points per scan axis
%   xyWindow 2.5         xy scan size (um)
%   tiltWindow [3 4.5]   xz/yz scan size [sideways z] (um)
%   steerBy 'lean'       ('sym' = old way, by symmetry)
%   leanPart 'all'       'upper' = only the part above the bead (used by alignStedTail)
%   upperFrom 0.8        with 'upper': rows from 0.8 um above the bead centre
%   maxJump 1.0          bead jump between scans that counts as a problem (um)
% Saves stedTilt_<time>\ and stedTilt_last.mat (where the bead ended).

%% alignStedTail - two steps in yz, fast scans: lean, then the upper tail
% Step 1: sted1 removes the lean (alignStedTilt, yz).
% Step 2: sted2 straightens the faint tilted line ABOVE the bead.
%   res = alignStedTail(struct('centre', [3323.33 733.07], 'z', 4915.21));
%   res = alignStedTail();                               % from where the last run left the bead
%   res = alignStedTail(struct('steps', 'upper'));       % step 2 only
% Options:
%   steps 'both'         'lean' = step 1 only, 'upper' = step 2 only
%   leanMirror 'sted1'   upperMirror 'sted2'
%   leanDone 0.005       step 1 aligned when |lean| is below this
%   upperDone 0.02       step 2 aligned when the upper part's |lean| is below this
%   upperFrom 0.8        the upper part starts this far above the bead centre (um)
%   fastScan true
%   leanOpts / upperOpts struct of alignStedTilt options for one step only,
%                        e.g. 'upperOpts', struct('tiltWindow', [3 6])  (taller scan)
%   any other alignStedTilt option goes to both steps.

%% alignStedLine - line scans through the bead at one z plane, one mirror
% Makes the bead's profile symmetric left/right along one line.
%   res = alignStedLine(struct('zPlanes', 4915.21, 'centre', [3323.33 733.07]));   % one plane, sted2
%   res = alignStedLine(struct('zPlanes', [4958.83 4959.58], 'axes', 'y'));        % two planes
% Options:
%   zPlanes              one z (um) or two; [] = from stedTilt_last.mat
%   planeMirrors         one mirror per plane (one plane: {'sted2'}; two: {'sted2','sted1'})
%   axes 'yx'            doneFrac 0.05, maxCycles 5, maxPasses 3
%   step 20, minStep 5, maxStep 80, maxTravel 600
%   lineHalf []          half length of the line (um; [] = automatic)
%   lineStep 0.05        um between points on the line
%   xyWindow 4.4, xyPoints 23
%   dimFrac 0.3, maxJump 0.4, maxShift 1.2
%   beadKind 'auto'      'shadow' or 'bright'

%% alignStedBead - symmetry of xy scans at two z planes (older method)
%   res = alignStedBead(struct('zPlanes', [4959.0 4960.4], 'centre', [-1.45 12.2]));
% Options: zPlanes (required), axis 'x', planeMirrors {'sted2','sted1'},
%   window [3.6 3.6] um, points [19 19], step 20, minStep 5, maxTravel 400,
%   edgeDrop 0.12, doneFrac 0.1, maxRounds 8, rSym 1.5 um.

%% centreStedBead - the bead in the middle of its shadow's circle, two planes
%   res = centreStedBead(struct('zPlanes', [4958.423 4961.034], 'centre', [-1.60 12.72]));
% Options: zPlanes (required), centre, planeMirrors {'sted2','sted1'}, window 2.4,
%   points 25, tol 0.05 um, minStep 30, maxStep 160, maxMoves 12, maxTravel 1000,
%   maxRounds 4.

%% maximizeStedBead - make the signal at one point as strong as possible (small moves)
%   res = maximizeStedBead();                                       % here
%   res = maximizeStedBead(struct('point', [-1.21 12.47 4970.2]));  % x y z um
% Options: mirrors {'sted2','sted1'}, axes 'xy', step 10, maxTravel 60,
%   readTime 0.1 s, nReads 3, minGain 0.01, maxRounds 8, xyWindow 2, xyPoints 21.

%% optimizeWithScans - maximise brightness in the main GUI's scan
%   res = optimizeWithScans(struct('startStep', 30, 'rounds', 3));
% Options: mirrors {'sted1','sted2'}, startStep 40, minStep 4, rounds 4,
%   minGain 0.01, metric 'peak'|'total', maxScans 80, maxTravel 3000, noiseScans 3.

%% ======================= C. CHECKS =======================

%% defocusCheck - is the beam centred in the objective's back aperture?
% xy scans of the bead above and below the focus; the light's shift says
% where the beam is in the pupil. Nothing moves except the stage for scans.
%   res = defocusCheck(struct('centre', [3324.59 734.58], 'z', 4915, 'label', 'red'));            % A
%   res = defocusCheck(struct('centre', [3324.59 734.58], 'z', 4915, 'label', 'red', 'mode', 'B')); % B
% Options: mode 'A' (two planes z0 +- dz) | 'B' (a stack), dz 1 um,
%   zRange [-2 2], zStep 0.5 (mode B), pixel 0.2 um, maxPoints 61,
%   focusWindow 2.5, focusPoints 25, na 1.4, nImm 1.518, label.

%% ======================= D. CALIBRATION (tilt per mirror step, on the camera) ==========
% Camera in the focal plane of the f = 200 mm lens; close ThorCam and Kinesis,
% open the iris. Measures px/step and urad/step for + and - moves of every axis,
% then steers the spot back to where it started. The setup json is NOT changed:
% copy the printed "uradPerStep" line into that mirror's json entry yourself.
% Saved in outDir\<time>\ (calibration.mat, summary.txt, png).

%% calibrateLaserMirrors - the GENERAL calibration: one laser, its two mirrors
% Switches to that laser (red: STED AOM on, green off; green: green on, STED
% AOM off), calibrates its mirrors with calibratePiezoMirrors, then puts the
% lasers back. calibrateRedMirrors and calibrateGreenMirrors are this.
%   cal = calibrateLaserMirrors('red');      % sted1, sted2, centred first with sted1
%   cal = calibrateLaserMirrors('green');    % green1, green2, centred first with green2
% Options: every calibratePiezoMirrors option below, plus lasers true
%   (false = leave the lasers as they are), settle_s_laser 1.
%   Only that laser's mirrors may be given.

%% calibrateRedMirrors - the RED one: calibrateLaserMirrors('red', opts)
%   cal = calibrateRedMirrors();
%   cal = calibrateRedMirrors(struct('mirrors', {{'sted2'}}, 'steps', 300));

%% calibratePiezoMirrors - the calibration engine (the old red command)
% Lasers are not switched: have the beam on the camera yourself.
%   cal = calibratePiezoMirrors();                                         % sted1 and sted2
%   cal = calibratePiezoMirrors(struct('mirrors', {{'sted2'}}, 'steps', 300));
% Options:
%   mirrors {'sted1','sted2'}   centreWith 'sted1' (centres the spot first; '' = no)
%   steps 500         steps per move (~30 px on the camera)
%   cycles 5          +/- pairs per axis
%   settle_s 0.3, nAvg 3, exposure_ms [] (automatic)
%   focal_mm 200, pixel_um [] (from the camera), telescopeMag 1
%   returnToStart true, returnTol_px 0.5
%   centreTarget [] (camera centre), centreTol_px 0.5
%   live true, plot true, outDir 'C:\lab\piezoMirrorCalibration'

%% calibrateGreenMirrors - the GREEN one: calibrateLaserMirrors('green', opts)
%   cal = calibrateGreenMirrors();                                         % green1 and green2
%   cal = calibrateGreenMirrors(struct('mirrors', {{'green1'}}, 'steps', 300));

%% ======================= E. GREEN ON RED (camera) =======================

%% alignGreenOnRed - the green spot onto the red one, the red camera alignment on green
% Red on -> the red spot = the target; green on -> alignStedBeam's procedure
% (sweepAxis 'xy', same settings, same live window) with green1 walked to its
% 15%-dimmer edges (edgeDrop 0.15, the same as red) and green2 bringing the spot back
% onto RED (not the camera centre); then red and green measured again -> the final distance.
% Switches the lasers itself and puts them back. No colour checks.
%   res = alignGreenOnRed();
%   res = alignGreenOnRed(struct('sweepOpts', struct('maxRounds', 8)));
%   res = alignGreenOnRed(struct('mirror', 'green1', 'walkMirror', 'green2'));  % roles swapped
% Options:
%   mirror 'green2'       the mirror that re-centres onto red
%   walkMirror 'green1'   the mirror walked to its edges
%   sweepOpts struct()    any alignStedBeam / sweepAxis option (maxRounds 20,
%                         edgeDrop 0.15 (edges at 85% of the best), doneFrac
%                         0.05, edgeStep 100, ...)
%   tol_px 1              already this close = nothing to do
%   maxExposure_ms 200    exposure limit while looking for a spot
%   exposurePeak 0.5, nAvg 3, settle_s 0.5 (after switching the lasers)
%   outDir 'C:\lab\piezoMirrorCalibration'

%% ======================= F. GREEN ON A GOLD BEAD, TWO HEIGHTS (scans) =======================

%% alignGreenTwoZ - lines at z0 and z0 + dz on a gold bead
% First: an xy scan at z0 (xyHalf 1.5 um, 31 x 31) finds the bead; the lines start
% there. No bead: scanned again, then the run stops (xyFirst false = skip it).
% Per axis (x, then y), per round:
%   (order: 2 first, then 1)
%   1. green1: x lines at z0 and z0 + dz; the peaks (asymmetric Gaussian fit)
%      brought on top of each other: |peak(+dz) - peak(z0)| <= tol.
%   2. green2: x lines at +dz only; made symmetric: |skew| <= symTol,
%      skew = (right width - left width) / (sum) of the fit.
% x is repeated (passes, up to axisPasses 8) until nothing moves, THEN y; rounds
% repeat until one starts within tol everywhere and nothing moves.
% No fit on a line: scanned once more; still no fit: you click the peak (or Stop).
% Closed loop: a probe move measures the change per step, then moves of 80%
% of the predicted way, a scan after each. STOP button / closing the window = stop.
%   % res = alignGreenTwoZ(struct('centre', [3324.93 734.28], 'z0', 4906.5));
%   % res = alignGreenTwoZ(struct('centre', [3324.93 734.28], 'z0', 4906.5, 'dz', 1.0, 'axes', 'x'));
% Options:
%   centre [x y], z0      the bead (default: the stage's position)
%   dz 1.5                um above and below z0
%   tol 0.05              um, peak match;  symTol 0.01  skew at +dz
%   symLevel 0.2          the skew is measured at 20% of the height (the tails); 0.5 = half height
%   aimFrac 0.5           once moving, aim inside 50% of the tol
%   matchMirror 'green1', symMirror 'green2', mirrorAxes [1 2], axes 'xy'
%   xyFirst true, xyHalf 1.5, xyPoints 31, maxShift 1.5 (um from centre)
%   focusFirst false (true: after the xy scan an xz scan (x +- xzHalf 3.0, z0 +- zHalf 3.0 um; xzPoints 25 on both), the
%     brightest z = new z0, an xy scan there; no questions)
%   maxRounds 4, axisPasses 8, lineHalf 3.0 um, linePoints 121, pixelTime 0.015, fastScan false
%   probeStep 500, probeSteps 3 (test steps; only worse = back), minStep 5, maxStep 500, gain 0.8, maxMoves 15
%   mode 'sweep' (default): each part steps sweepStep 50 to the + side, a scan after
%     each, until an EDGE; back to the start; the same to the - side; then to the
%     best point (smallest |value|). EDGES: 10 points in a row worse than the best
%     (sweepWorse), bead peak below dimKcps 100, no peak twice, peak within 0.5 um
%     of a line end (edgeMargin), 2000 steps from the start (sweepMax). Boxes: before
%     each part, at the + edge (go - side / skip / stop), at the best (go / stay / stop).
%     Near tol (|value| <= fineZone 3 x tol): steps of sweepFine 20 instead of 50.
%     The side that improved in the last sweep (same mirror, same axis) goes first.
%     Kept between runs in dirFile (greenTwoZ_lastDirs.mat in piezoMirrorCalibration).
%     A sweep point within tol: the sweep stops and stays there.
%     maxOneMove 400: no move bigger than 400 steps in one go (bigger ones in pieces).
%     Crossed 0 without a point within tol: back in steps of 50, of crossStep 20 when close
%     (|value| <= fineZone 3 x tol), at most crossMax 5
%     until within tol (then stays).
%     At the best point not within tol: closer in steps of 20 (the sweep's slope says
%     which way; fineMax 30, fineWorse 6); still not: to the start and to it again
%     (bestRetries 8), closer again.
%   mode 'estimate': the older one - test steps, then the estimate to reach 0:
%   symStep 200 (green2 steps), symProbeSteps 10 (green2 test steps), symStay false (true = once symmetric, green2 not checked again on that axis)
%   askMoves true: before EVERY move a box with the suggested steps - OK, or type
%     your own (+/-), 0 = done with this part, Cancel = STOP; before each part
%     Go / Skip / Stop. askMoves false = runs on its own as before.
%   maxTravel 5000 (steps from the start, per mirror axis), dimKcps 100 (stop when the
%   bead peak is below 100 kcps), dimFrac 0 (off)
%   outDir 'C:\lab\piezoMirrorCalibration' (saves greenTwoZAlign_<time>)

%% ======================= TYPICAL ORDER =======================
% 1. alignStedBeam             - beam through the iris (camera)
% 2. alignStedTilt or alignStedTail  - bead straight in xz / yz (scans)
% 3. alignStedLine (one plane, sted2) - symmetric at z0
% 4. defocusCheck              - centred in the objective?
% Green has its own twins (alignGreenTilt, alignGreenTail, alignGreenLine) and
% alignGreenOnRed puts the green spot on the red one on the camera.
