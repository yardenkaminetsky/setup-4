function A = sweepFit1D(rec, opts)
% sweepFit1D - analysis A of a sweep (sweepAxis): brightness and shape
% against the spot's position along the sweep, each fitted with "an
% opening blurred by the beam":
%   y(s) = bg + amp * 0.5 * [erf((s - e1)/(sqrt2*w1)) - erf((s - e2)/(sqrt2*w2))]
% (a flat top between e1 and e2 with soft edges of widths w1, w2; when the
% opening is small compared with the beam it becomes a single peak). The
% edges are where the fitted curve has dropped edgeDrop below its top
% ("starts to fade / lose its symmetry"); the middle is halfway between.
%
%   A = sweepFit1D(rec)
%   A = sweepFit1D(rec, struct('score', 'brightness', 'edgeDrop', 0.05))
%
% rec: the recording from sweepAxis (fields s, b, shape, ok, sat, dir).
% Options: score 'both' (each side takes whichever of brightness / shape
% drops first), 'brightness' or 'shape'; edgeDrop 0.05; byDir true (also
% fit the + direction and the - direction frames alone).
%
% A: middle, sigma (1 standard deviation, from the fit), edges [lo hi],
% edgeSource (which curve set each edge), middle50 (halfway between the
% brightness curve's 50% points: the opening's edges for a beam smaller
% than it), middlePlus / middleMinus (from the + / - direction frames
% alone), bright / shape (the two fits: parameters, curve, edges), ok, msg.

if nargin < 2 || isempty(opts), opts = struct(); end
o = struct('score', 'both', 'edgeDrop', 0.05, 'byDir', true);
fn = fieldnames(opts);
for k = 1:numel(fn)
    if ~isfield(o, fn{k}), error('sweepFit1D:opts', 'Unknown option "%s".', fn{k}); end
    o.(fn{k}) = opts.(fn{k});
end
o.score = lower(char(o.score));

A = struct('middle', NaN, 'sigma', NaN, 'edges', [NaN NaN], 'edgeSource', '', 'middle50', NaN, ...
    'middlePlus', NaN, 'middleMinus', NaN, 'bright', [], 'shape', [], 'ok', false, 'msg', '', 'score', o.score);
s = rec.s(:);
useB = isfinite(s) & isfinite(rec.b(:)) & ~rec.sat(:);
% the shape only where the spot is still bright: in dim frames noise makes it look worse
bTop = max([rec.b(useB); 0]);
useS = isfinite(s) & isfinite(rec.shape(:)) & rec.ok(:) & ~rec.sat(:) & rec.b(:) >= 0.5 * bTop;
A.bright = fitBox(s(useB), rec.b(useB), o.edgeDrop);
A.shape = fitBox(s(useS), rec.shape(useS), o.edgeDrop);
A.middle50 = A.bright.mid50;

% per side: the edge of the curve(s) that count (with 'both' the inner one)
switch o.score
    case 'brightness', cand = {A.bright};      names = {'brightness'};
    case 'shape',      cand = {A.shape};       names = {'shape'};
    otherwise,         cand = {A.bright, A.shape}; names = {'brightness', 'shape'};
end
[lo, hi, sLo, sHi, srcLo, srcHi] = innerEdges(cand, names);
if numel(cand) > 1 && isfinite(lo) && isfinite(hi) && lo >= hi
    % the two curves' edges cross (one of them is one-sided): use one curve alone
    for k = 1:numel(cand)
        if isfinite(cand{k}.lo) && isfinite(cand{k}.hi)
            [lo, hi, sLo, sHi, srcLo, srcHi] = innerEdges(cand(k), names(k));
            break
        end
    end
end
A.edges = [lo hi];
A.edgeSource = sprintf('- edge: %s, + edge: %s', orNone(srcLo), orNone(srcHi));
if isfinite(lo) && isfinite(hi) && hi > lo
    A.middle = (lo + hi) / 2;
    A.sigma = 0.5 * hypot(sLo, sHi);
    A.ok = true;
else
    A.msg = sprintf('no edge seen on the %s side', strjoin([repmat({'-'}, 1, ~isfinite(lo)), ...
        repmat({'+'}, 1, ~isfinite(hi))], ' and '));
    if isfinite(lo) && isfinite(hi), A.msg = 'the edges cross'; end
end
if o.byDir
    oo = o; oo.byDir = false;
    for d = [1 -1]
        r = subRec(rec, rec.dir(:) == d);
        a = sweepFit1D(r, oo);
        if d > 0, A.middlePlus = a.middle; else, A.middleMinus = a.middle; end
    end
    % the two directions disagree by more than the fit allows: widen sigma
    if isfinite(A.middlePlus) && isfinite(A.middleMinus)
        A.sigma = max(A.sigma, abs(A.middlePlus - A.middleMinus) / 2);
    end
end
end

% =====================================================================
function [lo, hi, sLo, sHi, srcLo, srcHi] = innerEdges(cand, names)
lo = NaN; hi = NaN; sLo = NaN; sHi = NaN; srcLo = ''; srcHi = '';
for k = 1:numel(cand)
    F = cand{k};
    if isfinite(F.lo) && (isnan(lo) || F.lo > lo), lo = F.lo; sLo = F.sigLo; srcLo = names{k}; end
    if isfinite(F.hi) && (isnan(hi) || F.hi < hi), hi = F.hi; sHi = F.sigHi; srcHi = names{k}; end
end
end

function F = fitBox(s, y, drop)
% Least-squares fit of the flat-top-with-soft-edges curve; edges where it
% is (1 - drop) x its top, their uncertainty from the fit's covariance.
F = struct('ok', false, 'p', [], 'lo', NaN, 'hi', NaN, 'sigLo', NaN, 'sigHi', NaN, 'mid50', NaN, ...
    'top', NaN, 'level', NaN, 'drop', drop, 'curve', zeros(0, 2), 'rmsResid', NaN, 'n', numel(s), 'msg', '');
if numel(s) < 12, F.msg = 'too few frames'; return; end
s0 = mean(s); ss = std(s);
if ss < eps, F.msg = 'no spread in position'; return; end
x = (s - s0) / ss;
ys = sort(y);
bg0 = ys(max(1, round(0.05 * numel(ys))));
top0 = ys(max(1, round(0.95 * numel(ys))));
amp0 = top0 - bg0;
if amp0 <= 0, amp0 = max(abs(top0), eps); end
above = x(y > bg0 + amp0 / 2);
if numel(above) >= 2, e10 = min(above); e20 = max(above); else, e10 = -0.3; e20 = 0.3; end
if e20 - e10 < 0.05, e10 = e10 - 0.05; e20 = e20 + 0.05; end
w0 = max((e20 - e10) / 8, 0.02);
p0 = [bg0, amp0, e10, e20, log(w0), log(w0)];
sy = max(std(y), eps);
cost = @(p) sum(((model(p, x) - y) / sy).^2);
op = optimset('MaxFunEvals', 8000, 'MaxIter', 8000, 'TolX', 1e-8, 'TolFun', 1e-10, 'Display', 'off');
p = fminsearch(cost, p0, op);
p = fminsearch(cost, p, op);                         % restart: fminsearch can stall
if p(3) > p(4), p([3 4 5 6]) = p([4 3 6 5]); end
F.p = p;
F.ok = true;
xf = linspace(min(x), max(x), 3000)';
F.curve = [s0 + ss * xf, model(p, xf)];
r = model(p, x) - y;
dof = max(numel(x) - numel(p), 1);
F.rmsResid = sqrt(sum(r.^2) / dof);
% a drop counts only if it is well above the frame-to-frame noise (at most
% 15%: the scan itself goes only 30% down)
drop = min(max(drop, 3 * F.rmsResid / max(max(F.curve(:, 2)), eps)), 0.15);
F.drop = drop;
[lo, hi, top, level] = edgesOf(p, xf, drop);
F.top = top; F.level = level;
F.lo = s0 + ss * lo;  F.hi = s0 + ss * hi;
F.mid50 = s0 + ss * (p(3) + p(4)) / 2;
% uncertainty of the edges: covariance of the parameters (Jacobian of the
% model), carried to the edges by their numeric derivatives
J = zeros(numel(x), numel(p));
dp = 1e-4 * max(1, abs(p));
for j = 1:numel(p)
    e = zeros(size(p)); e(j) = dp(j);
    J(:, j) = (model(p + e, x) - model(p - e, x)) / (2 * dp(j));
end
C = F.rmsResid^2 * pinv(J' * J);
gLo = NaN(1, numel(p)); gHi = gLo;
for j = 1:numel(p)
    e = zeros(size(p)); e(j) = dp(j);
    [l1, h1] = edgesOf(p + e, xf, drop);
    [l2, h2] = edgesOf(p - e, xf, drop);
    gLo(j) = (l1 - l2) / (2 * dp(j));
    gHi(j) = (h1 - h2) / (2 * dp(j));
end
F.sigLo = ss * sqrt(max(gLo * C * gLo', 0));
F.sigHi = ss * sqrt(max(gHi * C * gHi', 0));
if ~isfinite(F.lo), F.sigLo = NaN; end
if ~isfinite(F.hi), F.sigHi = NaN; end
end

function y = model(p, x)
y = p(1) + p(2) * 0.5 * (erf((x - p(3)) / (sqrt(2) * exp(p(5)))) - erf((x - p(4)) / (sqrt(2) * exp(p(6)))));
end

function [lo, hi, top, level] = edgesOf(p, xf, drop)
% Where the fitted curve, going out from its top, first falls below
% (1 - drop) x the top. NaN on a side where it does not within the data.
yf = model(p, xf);
[top, it] = max(yf);
level = (1 - drop) * top;
lo = NaN; hi = NaN;
if ~(top > 0), return; end                   % no positive top: no edges
i = find(yf(1:it) < level, 1, 'last');
if ~isempty(i), lo = xf(i) + (level - yf(i)) * (xf(i + 1) - xf(i)) / (yf(i + 1) - yf(i)); end
j = find(yf(it:end) < level, 1, 'first');
if ~isempty(j)
    j = j + it - 1;
    hi = xf(j - 1) + (level - yf(j - 1)) * (xf(j) - xf(j - 1)) / (yf(j) - yf(j - 1));
end
end

function r = subRec(rec, keep)
r = rec;
f = {'s', 'b', 'shape', 'ok', 'sat', 'dir'};
for k = 1:numel(f), v = rec.(f{k}); r.(f{k}) = v(keep); end
end

function s = orNone(s)
if isempty(s), s = 'none'; end
end
