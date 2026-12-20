function u = upperLean(img, a, b, q, opts)
% upperLean - the angle of the UPPER part of a bead in an xz or yz scan: the
% faint tilted line above the bead (20 Dec 2026, the user: "reduce the upper
% part of the picture - the tilted line, bright and next to it dark").
% For alignStedTilt with leanPart 'upper' (alignStedTail: sted2 straightens it).
%
%   q = tiltSymmetry(img, a, b);
%   u = upperLean(img, a, b, q);
%
% img: rows = b (z), columns = a (x or y), um. q: tiltSymmetry's result (its
% centre q.c = [a z], q.bg, q.noise).
% Rows from q.c(2) + upperFrom (0.8 um) above the bead's centre to the top
% of the scan (minus 1 row). In each row, the light above bg + 3 noise within
% +-halfW (1.5 um) of the bead's centre: its centre (weighted). A straight
% line (weighted by each row's light) through those centres against z:
% u.lean = um sideways per um up (0 = the upper part stands straight above
% the bead), u.angle in degrees, u.offset the line's sideways place at the
% first row against the bead's centre, u.light the upper light as a
% fraction of the bead's, u.nRows the rows used. u.lean is NaN when fewer
% than minRows rows have light (no upper part to measure).

if nargin < 5, opts = struct(); end
o = struct('upperFrom', 0.8, 'halfW', 1.5, 'minRows', 4, 'kNoise', 3);
fn = fieldnames(opts);
for k = 1:numel(fn), o.(fn{k}) = opts.(fn{k}); end
u = struct('lean', NaN, 'angle', NaN, 'offset', NaN, 'light', NaN, 'nRows', 0, 'rows', zeros(0, 1), ...
    'centres', zeros(0, 1), 'weights', zeros(0, 1));
if isempty(q) || q.lost || any(~isfinite(q.c)), return; end
a = double(a(:)'); b = double(b(:)');
img = double(img);
if b(end) < b(1), b = fliplr(b); img = flipud(img); end
D = img - q.bg - o.kNoise * q.noise;
D(D < 0) = 0;
inA = abs(a - q.c(1)) <= o.halfW;
rows = find(b >= q.c(2) + o.upperFrom & (1:numel(b)) < numel(b));
if isempty(rows), return; end
W = zeros(numel(rows), 1); C = NaN(numel(rows), 1);
for k = 1:numel(rows)
    p = D(rows(k), :) .* inA;
    W(k) = sum(p);
    if W(k) > 0, C(k) = sum(p .* a) / W(k); end
end
ok = W > 0 & isfinite(C);
u.nRows = nnz(ok);
mainLight = sum(sum(D(abs(b - q.c(2)) <= 0.6, inA)));
u.light = sum(W) / max(mainLight, eps);
u.rows = b(rows(ok))'; u.centres = C(ok); u.weights = W(ok);
if u.nRows < o.minRows, return; end
z = u.rows - q.c(2); w = u.weights / sum(u.weights);
zm = sum(w .* z); cm = sum(w .* u.centres);
den = sum(w .* (z - zm).^2);
if ~(den > 0), return; end
u.lean = sum(w .* (z - zm) .* (u.centres - cm)) / den;
u.angle = atand(u.lean);
u.offset = cm + u.lean * (z(1) - zm) - q.c(1);
end
