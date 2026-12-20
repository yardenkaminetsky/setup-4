function res = alignStedTail(opts)
% alignStedTail - STED (red) alignment on a bright bead in YZ, two steps
% (20 Dec 2026, the user: "xy then fast scan, then moving the mirror for no
% tilt, then moving the second mirror to reduce the upper part of the
% picture - the tilted line, bright and next to it dark"):
%   1. LEAN:  sted1 y walks until the bead stands straight in yz
%             (alignStedTilt: xy scan -> fast yz scans -> passes, best
%             point, steering; |lean| <= leanDone)
%   2. UPPER: sted2 y walks until the UPPER part of the yz picture (rows
%             from 0.8 um above the bead's centre: the faint tilted line)
%             stands straight too (alignStedTilt with leanPart 'upper';
%             |upper lean| <= upperDone). The centre still follows the bead.
% Each step asks its own questions (best point, aligned point, Continue the
% search, Wrong way - turn around) in its own window, as alignStedTilt does.
% Step 2 starts where step 1 left the bead.
%
%   res = alignStedTail(struct('centre', [3323.33 733.07], 'z', 4915.21));
%   res = alignStedTail();                      % z / centre where the last run left the bead
%   res = alignStedTail(struct('steps', 'upper'));   % step 2 only
%
% Options: centre, z (as alignStedTilt; [] = where the last alignStedTilt
%   run left the bead), steps 'both' ('lean' = step 1 only, 'upper' = step 2
%   only), leanMirror 'sted1', upperMirror 'sted2', leanDone 0.005,
%   upperDone 0.02 (the upper part is faint: its angle is noisier),
%   upperFrom 0.8 um, fastScan true, leanOpts / upperOpts (structs: any
%   further alignStedTilt option for that step only, e.g. struct('maxRounds',
%   2)), and any alignStedTilt option for both steps (scanFcn, answerFcn,
%   outDir, live, ...).
% res.lean / res.upper: the two alignStedTilt results; res.stopReason.
%
% See also alignStedTilt, upperLean, tiltSymmetry.

if nargin < 1, opts = struct(); end
d = struct('centre', [], 'z', [], 'steps', 'both', 'leanMirror', 'sted1', 'upperMirror', 'sted2', ...
    'leanDone', 0.005, 'upperDone', 0.02, 'upperFrom', 0.8, 'fastScan', true, 'leanOpts', struct(), 'upperOpts', struct());
own = fieldnames(d);
pass = struct();                     % options passed on to both steps
fn = fieldnames(opts);
for k = 1:numel(fn)
    if any(strcmp(fn{k}, own)), d.(fn{k}) = opts.(fn{k}); else, pass.(fn{k}) = opts.(fn{k}); end
end
if ~any(strcmp(d.steps, {'both', 'lean', 'upper'}))
    error('alignStedTail:opts', 'steps: ''both'' (default), ''lean'' or ''upper''.');
end
res = struct('lean', [], 'upper', [], 'stopReason', '');
centre = d.centre; z = d.z;

% ---- step 1: the lean, with sted1 ----
if any(strcmp(d.steps, {'both', 'lean'}))
    fprintf('\n<strong>==== alignStedTail STEP 1 of %d: %s y removes the LEAN in yz ====</strong>\n', ...
        ifelse(strcmp(d.steps, 'both'), 2, 1), d.leanMirror);
    o1 = merge(pass, struct('axes', 'y', 'mirror', d.leanMirror, 'fastScan', d.fastScan, ...
        'doneLean', d.leanDone, 'tolLean', d.leanDone, 'centre', centre, 'z', z));
    o1 = merge(o1, d.leanOpts);
    res.lean = alignStedTilt(o1);
    centre = res.lean.centre(1:2); z = res.lean.centre(3);
    if ~strcmp(d.steps, 'both') || ~stepGoesOn(res.lean)
        res.stopReason = ['step 1 (lean): ' res.lean.stopReason];
        fprintf('\nalignStedTail: %s\n', res.stopReason);
        return
    end
end

% ---- step 2: the upper part, with sted2 ----
fprintf('\n<strong>==== alignStedTail STEP %d: %s y straightens the UPPER part of the yz picture ====</strong>\n', ...
    ifelse(strcmp(d.steps, 'both'), 2, 1), d.upperMirror);
o2 = merge(pass, struct('axes', 'y', 'mirror', d.upperMirror, 'fastScan', d.fastScan, 'leanPart', 'upper', ...
    'upperFrom', d.upperFrom, 'doneLean', d.upperDone, 'tolLean', d.upperDone, 'centre', centre, 'z', z));
o2 = merge(o2, d.upperOpts);
res.upper = alignStedTilt(o2);
res.stopReason = ['step 2 (upper part): ' res.upper.stopReason];
fprintf('\nalignStedTail: %s\n', res.stopReason);
end

function tf = stepGoesOn(r)
% step 2 runs unless step 1 was stopped by you or by a check
tf = ~contains(r.stopReason, {'STOP', 'stopped by you', 'no bright bead', 'incomplete', 'jumped'});
end

function o = merge(o, add)
fn = fieldnames(add);
for k = 1:numel(fn), o.(fn{k}) = add.(fn{k}); end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end
