function [o, help] = defaults(routine)
% stedgui.defaults - the settings of one routine of the STED alignment
% window, with the values the old command-line routines used.
%
%   [o, help] = stedgui.defaults(routine)
%
%   'align'       rounds of x and y until aligned (was alignStedBeam)
%   'axis'        one axis, again while it gets brighter (was sweepAxis('x'))
%   'check'       one look per axis, nothing changes (was checkStedAlignment)
%   'steps'       small steps towards more light (was alignByBrightnessSteps)
%   'greenOnRed'  the green spot onto the red one (was alignGreenOnRed)
%   'centre'      the near mirror puts the spot on the target
%   'record'      recording test: the far mirror moves testSteps out and back
%                 in one move each, every camera picture recorded; says how
%                 many pictures per step a continuous scan gets
%
% help.(name) says in a few words what each setting does (the window's
% Settings tab shows it).

if nargin < 1 || isempty(routine), routine = 'align'; end
L = {
    'routine',        routine,  'what is run'
    'pair',           'sted',   'sted: sted2 walks, sted1 re-centres; green: green1 walks, green2 re-centres'
    'axes',           'xy',     'xy = each round: the far mirror x, then y, to the brightest point; then the near mirror centres. Or only x / only y'
    'scan',           'steps',  ['steps = a move, a picture, the next move (step sizes: edgeStep / edgeMinStep); ' ...
                                 'continuous = one move per pass with every camera picture recorded, stopped at the edge; ' ...
                                 'the near mirror then also centres in one move per axis (stopped past the centre, then back)']
    'overshoot',      true,     ['overshoot: when the middle drifts the same way round after round, the far mirror goes past it ' ...
                                 'by what that drift says is still to come (never past where the sweep saw the spot)']
    'overshootDamp',  0.7,      'overshoot: this share of the predicted way past the middle'
    'overshootMax',   3,        'overshoot: at most this many times the middle''s distance past it'
    'walk',           false,    ['walk: when the rounds close in too slowly on an axis, the far and near mirror of that ' ...
                                 'axis move together (in turns) towards more light until it stops getting brighter; then the rounds go on']
    'walkRounds',     3,        'walk: starts when, at the pace of the last two rounds, more than this many rounds would still be needed'
    'walkMinStep',    300,      'walk: far-mirror steps per move at least (else a quarter of the way the rounds say is still to go)'
    'walkMaxStep',    3000,     'walk: far-mirror steps per move at most'
    'walkMaxMoves',   30,       'walk: at most this many moves'
    'walkDrop',       0.02,     'walk: past the brightest point it goes on until two moves in a row are this much darker (or 3x the noise; 0.02 = 2%)'
    'walkPatience',   4,        'walk: it also ends after this many moves in a row without getting brighter'
    'walkTol_px',     3,        'walk: if the near mirror''s one move leaves the spot further than this from the target (camera px), small moves follow'
    'edgeDrop',       0.15,     'an edge = where the spot is this much dimmer than the best of the round (0.15 = 15%)'
    'edgeStep',       100,      'steps per move while walking to an edge'
    'edgeMinStep',    20,       'the smallest step, close to an edge'
    'maxSteps',       20000,    'safety cap: a sweep never goes further than this many steps from where it started (the camera edge normally ends it first)'
    'camMargin_px',   120,      'a sweep pass ends when the spot comes this close to the camera edge (camera px)'
    'stuckSteps',     1500,     'stuck mirror: after this many steps in a sweep the spot must have moved stuckPx (else the run stops)'
    'stuckPx',        5,        'stuck mirror: the spot must move at least this far (camera px) in stuckSteps steps'
    'edgeBeyond',     0.1,      'continuous scan: past an edge it goes on until this much darker again (0.1 = 10 points), so the fit sees the fall'
    'edgeFrames',     2,        'continuous scan: an edge needs this many pictures in a row below it (noise)'
    'testSteps',      600,      'recording test: how far the far mirror moves out (and back)'
    'firstDir',       1,        'the first edge is looked for in this direction (+1 / -1)'
    'fitDrop',        0.05,     'the middle is halfway between where the fit falls this much below its top'
    'doneFrac',       0.05,     'aligned: in one round the brightest point (the middle) within this share of the scan width from the camera centre, on x and on y (0.05 = 5%)'
    'donePx',         [],       'aligned: the middle within this many camera px (empty = use doneFrac)'
    'maxRounds',      20,       'at most this many rounds'
    'minGain',        0.01,     'brighter by more than this = improved; darker by more = go back (0.01 = 1%)'
    'ask',            false,    'ask before the far mirror goes to the middle'
    'centreFirst',    true,     'the near mirror centres the spot before the first round'
    'centreTol_px',   0.5,      'how close the camera-guided moves bring the spot (camera px)'
    'checkCentre_px', 2,        'check: the spot must be this close to the target (camera px)'
    'settle_s',       0.3,      'wait after each move before the picture (s)'
    'nAvg',           3,        'pictures averaged for one spot position'
    'nLight',         10,       'pictures for one brightness measurement'
    'exposurePeak',   0.5,      'automatic exposure: the peak at this share of full scale'
    'cropHalf',       80,       'brightness from a cut-out this big around the spot (half width, in 2x2 pixel blocks)'
    'greenFirst',     true,     'STED: first check that the green spot is on the target'
    'greenTol_px',    2,        'the green spot must be this close to the target (camera px)'
    'colourCheck',    true,     'before a run moves a mirror: the spot must be its beam''s colour (red = STED, green = green; unclear = no check)'
    'greenMinRatio',  2,       'the green spot''s green pixels at least this x its red / blue ones'
    'greenAfter',     true,     'STED: afterwards, measure how far apart the green and STED spots are'
    'greenSettle_s',  1,        'wait after switching a laser (s)'
    'step',           100,      'brightness steps: far-mirror steps per move'
    'stepGain',       0.0005,   'brightness steps: a move must gain at least this (0.0005 = 0.05%)'
    'recheckEvery',   7,        'brightness steps: the curve again after this many moves'
    'maxStepsPerAxis', 60,      'brightness steps: at most this many moves per axis and pass'
    'maxPasses',      3,        'brightness steps: at most this many passes over the axes'
    'checkRed',       true,     'green on red: look at the red spot first (else the target is used)'
    'maxExposure_ms', 200,      'green on red: never a longer exposure than this (ms)'
    'save',           true,     'save every round (pictures and data) in outDir'
    'outDir',         'C:\lab\piezoMirrorCalibration', 'where runs are saved (a folder per run)'
    };
o = cell2struct(L(:, 2), L(:, 1), 1);
help = cell2struct(L(:, 3), L(:, 1), 1);
switch routine
    case 'align'
    case 'axis'
        o.axes = 'x';
        o.greenFirst = false; o.greenAfter = false;
    case 'check'
        o.edgeDrop = 0.3;
        o.centreFirst = false;
        o.greenFirst = false; o.greenAfter = false;
    case 'steps'
        o.settle_s = 0.5;
        o.greenFirst = false; o.greenAfter = false;
    case 'greenOnRed'
        o.pair = 'green';
        o.donePx = 2.5;
        o.settle_s = 0.5;
        o.greenFirst = false; o.greenAfter = false;
    case 'centre'
        o.greenFirst = false; o.greenAfter = false;
    case 'record'
        o.scan = 'continuous';
        o.greenFirst = false; o.greenAfter = false;
    otherwise
        error('stedgui:routine', 'Unknown routine "%s".', routine);
end
end
