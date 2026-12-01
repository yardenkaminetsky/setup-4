function f = plotSweep(rec, A, B, ttl)
% plotSweep - pictures of one sweep (sweepAxis) and its analyses.
%   f = plotSweep(rec, A, B)            % A = sweepFit1D(rec), B = sweepFit2D(rec)
%   f = plotSweep(rec, A, [])           % A only: brightness and ring symmetry
% Top: brightness and ring symmetry (how evenly the light around the core is
% spread all round, 1 = even) against position with A's fits and edges; B's
% zone lopsidedness along the sweep (must cross zero at the middle) and its
% mirror-fit cost. Bottom: the camera picture at A's two edges and at the
% middle, and each zone's light. Middles: A solid, B dashed.
if nargin < 4, ttl = 'sweep'; end
noB = isempty(B);
if noB
    B = struct('middle', NaN, 'sigma', NaN, 'features', [], 'cost', [], 'zoneNames', {{}});
    f = figure('Name', ttl, 'Color', 'w', 'Position', [60 60 1100 720]);
    tl = tiledlayout(f, 2, 3, 'TileSpacing', 'compact', 'Padding', 'compact');
else
    f = figure('Name', ttl, 'Color', 'w', 'Position', [60 60 1500 720]);
    tl = tiledlayout(f, 2, 4, 'TileSpacing', 'compact', 'Padding', 'compact');
end
title(tl, ttl, 'Interpreter', 'none');
s = rec.s; good = rec.ok & ~rec.sat; plus = rec.dir > 0;
cA = [0.85 0.33 0.1]; cB = [0 0.45 0.74];
shp = rec.shape;
if isfield(rec, 'ringEven'), shp = rec.ringEven; end

a = nexttile(tl); hold(a, 'on');
plot(a, s(plus & good), rec.b(plus & good), '.', 'Color', [0.2 0.2 0.2], 'MarkerSize', 7);
plot(a, s(~plus & good), rec.b(~plus & good), '.', 'Color', [0.55 0.55 0.85], 'MarkerSize', 7);
ext = rec.sFromTime & isfinite(s);
plot(a, s(ext), rec.b(ext), 'o', 'Color', [0.6 0.6 0.6], 'MarkerSize', 3);
if ~isempty(A.bright) && ~isempty(A.bright.curve), plot(a, A.bright.curve(:, 1), A.bright.curve(:, 2), '-', 'Color', cA, 'LineWidth', 1.5); end
marks(a, A, B);
xlabel(a, 'position along the sweep [px]'); ylabel(a, 'brightness [counts/ms]');
title(a, 'A: brightness (black +, blue -, o = position from time)', 'FontWeight', 'normal');

a = nexttile(tl); hold(a, 'on');
plot(a, s(plus & good), shp(plus & good), '.', 'Color', [0.2 0.2 0.2], 'MarkerSize', 7);
plot(a, s(~plus & good), shp(~plus & good), '.', 'Color', [0.55 0.55 0.85], 'MarkerSize', 7);
if ~isempty(A.shape) && ~isempty(A.shape.curve), plot(a, A.shape.curve(:, 1), A.shape.curve(:, 2), '-', 'Color', cA, 'LineWidth', 1.5); end
marks(a, A, B);
xlabel(a, 'position along the sweep [px]'); ylabel(a, 'ring symmetry (1 = even all round)');
title(a, 'A: shape - how evenly the light around the core is spread', 'FontWeight', 'normal');

if noB
    a = nexttile(tl); axis(a, 'off');
    text(a, 0, 0.6, {sprintf('A: middle %+.2f \\pm %.2f px', A.middle, A.sigma), ...
        sprintf('edges (%.0f%% below the fitted top): %+.2f, %+.2f px', 100 * A.bright.drop, A.edges)}, ...
        'FontSize', 11, 'VerticalAlignment', 'top');
    pictures(tl, rec, A, B);
    return
end

a = nexttile(tl); hold(a, 'on');
hl = gobjects(0);
if ~isempty(B.features)
    use = rec.ok & ~rec.sat & isfinite(rec.s) & ~cellfun(@isempty, rec.crop);
    sb = rec.s(use);
    for z = 1:numel(B.zoneNames)
        hl(z) = plot(a, sb, B.features(:, 5 * (z - 1) + 2), '.', 'MarkerSize', 6);
    end
    yline(a, 0, 'k:');
end
marks(a, A, B);
xlabel(a, 'position along the sweep [px]'); ylabel(a, 'lopsided along the sweep (/ zone light)');
if ~isempty(hl), legend(a, hl, B.zoneNames, 'Location', 'best'); end
title(a, 'B: each zone''s lopsidedness', 'FontWeight', 'normal');

a = nexttile(tl);
if ~isempty(B.cost)
    plot(a, B.cost(:, 1), B.cost(:, 2), '-', 'Color', cB, 'LineWidth', 1.2); hold(a, 'on');
    if isfinite(B.middle), xline(a, B.middle, '--', 'Color', cB, 'LineWidth', 1.2); end
    set(a, 'YScale', 'log');
end
xlabel(a, 'trial middle [px]'); ylabel(a, 'mismatch with the mirror image (chi^2 / pair)');
title(a, sprintf('B: mirror fit, middle %+.2f \\pm %.2f px', B.middle, B.sigma), 'FontWeight', 'normal');

pictures(tl, rec, A, B);

a = nexttile(tl); hold(a, 'on');
hz = gobjects(0);
if ~isempty(B.features)
    for z = 1:numel(B.zoneNames)
        hz(z) = plot(a, sb, B.features(:, 5 * (z - 1) + 1), '.', 'MarkerSize', 6);
    end
end
marks(a, A, B);
if ~isempty(hz), legend(a, hz, B.zoneNames, 'Location', 'best'); end
xlabel(a, 'position along the sweep [px]'); ylabel(a, 'zone light (/ its typical)');
title(a, 'B: each zone''s light', 'FontWeight', 'normal');
end

function pictures(tl, rec, A, B)
% the camera picture nearest to A's two edges and to the middle
pos = [A.edges(1), firstFinite(A.middle, B.middle), A.edges(2)];
nm = {'- edge', 'middle', '+ edge'};
for k = 1:3
    a = nexttile(tl);
    i = nearestFrame(rec, pos(k));
    if isempty(i), axis(a, 'off'); continue; end
    im = double(rec.crop{i}); im = im - median(im(:));
    imagesc(a, sqrt(max(im, 0))); axis(a, 'image'); colormap(a, gray);
    set(a, 'XTick', [], 'YTick', []);
    title(a, sprintf('%s: s = %+.1f px (frame %d)', nm{k}, rec.s(i), i), 'FontWeight', 'normal');
end
end

function marks(a, A, B)
yl = ylim(a);
if isfinite(A.edges(1)), xline(a, A.edges(1), ':', 'Color', [0.85 0.33 0.1]); end
if isfinite(A.edges(2)), xline(a, A.edges(2), ':', 'Color', [0.85 0.33 0.1]); end
if isfinite(A.middle), xline(a, A.middle, '-', 'Color', [0.85 0.33 0.1], 'LineWidth', 1.2); end
if isfinite(B.middle), xline(a, B.middle, '--', 'Color', [0 0.45 0.74], 'LineWidth', 1.2); end
ylim(a, yl);
grid(a, 'on');
end

function i = nearestFrame(rec, s0)
i = [];
if ~isfinite(s0), return; end
cand = find(isfinite(rec.s) & ~cellfun(@isempty, rec.crop));
if isempty(cand), return; end
[~, k] = min(abs(rec.s(cand) - s0));
i = cand(k);
end

function v = firstFinite(a, b)
if isfinite(a), v = a; else, v = b; end
end
