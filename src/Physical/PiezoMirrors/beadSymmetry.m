function q = beadSymmetry(img, xv, yv, opts)
% beadSymmetry - where is the bead pattern in an xy scan, and how symmetric
% is it in x and in y (for alignStedBead).
%
%   q = beadSymmetry(img, xv, yv);
%   q = beadSymmetry(img, xv, yv, struct('rSym', 1.5, 'hint', [x y], 'searchR', 1));
%   (hint: look for the pattern within searchR um of it; default 2*rSym)
%
% img: the scan (rows = y, columns = x), e.g. kcps; xv, yv: the axes (um).
% The surface reflection is a flat background: it is taken from the scan's
% border and subtracted, so a dark (shadow) and a bright pattern count the
% same (|difference|).
%
% q.xc, q.yc   centre of the pattern (um, the weighted centre of
%              |scan - background| within rSym)
% q.Ax, q.Ay   asymmetry in x / in y: the pattern compared with itself
%              mirrored about the vertical (horizontal) line through its
%              centre, sum|J - mirrored| / sum(|J| + |mirrored|) within rSym.
%              0 = perfectly symmetric; noise alone gives a small floor.
% q.lr         left / right: |J| summed left of the centre over right of it
% q.signal     sum |J| within rSym over pixels more than 2 noise above the
%              background;  q.noise: per pixel (from the border)
% q.lost       true = too little pattern above the noise to judge
% q.bg         the background (surface) level that was subtracted

if nargin < 4 || isempty(opts), opts = struct(); end
rSym = fieldOr(opts, 'rSym', 1.5);
hint = fieldOr(opts, 'hint', []);
searchR = fieldOr(opts, 'searchR', 2 * rSym);   % look for the pattern this close to the hint (um)
lostK = fieldOr(opts, 'lostK', 8);

img = double(img);
xv = double(xv(:)'); yv = double(yv(:)');
if ~isequal(size(img), [numel(yv) numel(xv)])
    if isequal(size(img), [numel(xv) numel(yv)]), img = img'; else
        error('beadSymmetry:size', 'The scan is %dx%d but the axes have %d (x) and %d (y) points.', ...
            size(img, 1), size(img, 2), numel(xv), numel(yv));
    end
end
[X, Y] = meshgrid(xv, yv);
b = 2;
border = [reshape(img(1:b, :), [], 1); reshape(img(end-b+1:end, :), [], 1); ...
    reshape(img(:, 1:b), [], 1); reshape(img(:, end-b+1:end), [], 1)];
bg = median(border);
noise = 1.4826 * median(abs(border - bg));
noise = max(noise, eps);
J = img - bg;
aJ = abs(J);
aJ(aJ < 2 * noise) = 0;                          % pixels at the noise level do not pull the centre

% centre: start at the strongest smoothed |J| (or the hint), then the
% weighted centre within rSym, three times
sm = conv2(abs(J), ones(3) / 9, 'same');
if ~isempty(hint) && all(isfinite(hint))
    w = sm .* (hypot(X - hint(1), Y - hint(2)) <= searchR);
    [~, k] = max(w(:));
else
    [~, k] = max(sm(:));
end
xc = X(k); yc = Y(k);
for it = 1:3
    in = hypot(X - xc, Y - yc) <= rSym;
    s = sum(aJ(in));
    if s <= 0, break; end
    xc = sum(aJ(in) .* X(in)) / s;
    yc = sum(aJ(in) .* Y(in)) / s;
end
in = hypot(X - xc, Y - yc) <= rSym;
signal = sum(aJ(in));                            % only pixels clearly above the noise count
nIn = max(nnz(in), 1);

% mirrored copies (linear interpolation; outside the scan = not used)
Jmx = interp2(X, Y, J, 2 * xc - X, Y, 'linear', NaN);
Jmy = interp2(X, Y, J, X, 2 * yc - Y, 'linear', NaN);
okx = in & isfinite(Jmx);
oky = in & isfinite(Jmy);
Ax = sum(abs(J(okx) - Jmx(okx))) / max(sum(abs(J(okx)) + abs(Jmx(okx))), eps);
Ay = sum(abs(J(oky) - Jmy(oky))) / max(sum(abs(J(oky)) + abs(Jmy(oky))), eps);
left = sum(abs(J(in & X < xc)));
right = sum(abs(J(in & X > xc)));

q = struct();
q.xc = xc; q.yc = yc;
q.Ax = Ax; q.Ay = Ay;
q.lr = left / max(right, eps);
q.signal = signal;
q.noise = noise;
q.bg = bg;
q.lost = signal < lostK * noise * sqrt(nIn) || ~isfinite(xc);
q.rSym = rSym;
q.mirrorUsed = nnz(okx) / nIn;                   % share of the disc that had a mirror pixel
end

function v = fieldOr(s, f, d)
if isfield(s, f) && ~isempty(s.(f)), v = s.(f); else, v = d; end
end
