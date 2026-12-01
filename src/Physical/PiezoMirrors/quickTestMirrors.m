function ok = quickTestMirrors(opts)
% quickTestMirrors - a few-minute check on the real setup that the camera,
% the centring with sted1, the step-size study, saving and the return to
% the middle all work, before a full stepSizeStudy. Small moves only (50
% and 200 steps, one cycle each), on sted1 and sted2, x and y; every axis
% is steered back, so the mirrors end where they started (spot centred).
%
%   ok = quickTestMirrors();
%
% Before: laser on, iris open, ThorCam closed, a real spot on the camera
% (if sted2 lost the beam: findSpot first). Results go to
% C:\lab\piezoMirrorCalibration\quickTest (not mixed with real runs).
% Ends with a PASS / FAIL line per check; a small miss when steering back
% (0.5-2 px) is a NOTE, not a failure. opts: any stepSizeStudy option
% (overrides the short settings, e.g. for an offline test).

if nargin < 1 || isempty(opts), opts = struct(); end
o = struct('stepList', [50 200], 'cycles', 1, ...
    'outDir', fullfile('C:\lab\piezoMirrorCalibration', 'quickTest'), 'plot', true);
fn = fieldnames(opts);
for k = 1:numel(fn), o.(fn{k}) = opts.(fn{k}); end

t = tic;
names = {};
pass = [];
before = {};
if ~isempty(o.outDir) && isfolder(o.outDir), before = {dir(fullfile(o.outDir, 'steps_*')).name}; end
try
    res = stepSizeStudy(o);
    err = '';
catch e
    res = struct([]);
    err = e.message;
end
mins = toc(t) / 60;

new = {};
txt = '';
if ~isempty(o.outDir) && isfolder(o.outDir)
    new = setdiff({dir(fullfile(o.outDir, 'steps_*')).name}, before);
    if ~isempty(new) && isfile(fullfile(o.outDir, new{end}, 'summary.txt'))
        txt = fileread(fullfile(o.outDir, new{end}, 'summary.txt'));
    end
end
stopLine = regexp(txt, 'STOPPED[^\n]*', 'match', 'once');

fprintf('\n==== quick test (%.1f min) ====\n', mins);
add('the study ran to the end', isempty(err) && ~isempty(res) && isempty(stopLine) && ...
    all(cellfun(@isempty, {res.stopError})), strtrim([err ' ' stopLine]));
if ~isempty(res)
    nAx = numel(res);
    add('every mirror axis measured (sted1 x, y, sted2 x, y)', nAx == 4 && ...
        all(arrayfun(@(r) all(isfinite(r.tableUrad(:))), res)), sprintf('%d axes', nAx));
    retErr = [res.returnErr_px];
    w = max(retErr);
    if w <= 0.5
        add('spot steered back after every size', true, sprintf('worst %.2f px', w));
    elseif w <= 2                                % a small miss: a comment, not a failure
        note('spot steered back after every size', sprintf('worst %.2f px (aimed for 0.5 px) - fine', w));
    else
        add('spot steered back after every size', false, sprintf('worst %.2f px', w));
    end
    br = vertcat(res.brightness);
    add('brightness steady (no clipping at these sizes)', max(br) - min(br) <= 15, ...
        sprintf('%.0f-%.0f%% of start', min(br), max(br)));
end
if ~isempty(o.outDir)
    files = {'summary.txt', 'stepSizeStudy.mat'};
    if o.plot && isempty(stopLine), files{end + 1} = 'stepSizeStudy.png'; end
    saved = ~isempty(new) && all(cellfun(@(f) isfile(fullfile(o.outDir, new{end}, f)), files));
    add('results saved', saved, ifelse(isempty(new), 'no folder', fullfile(o.outDir, new{end})));
end
if ~isempty(txt)
    tk = regexp(txt, 'first centred the spot: \(([\d.]+), ([\d.]+)\) -> \(([\d.]+), ([\d.]+)\)', 'tokens', 'once');
    add('sted1 centred the spot first', ~isempty(tk), ifelse(isempty(tk), 'no centring line', ...
        sprintf('(%s, %s) -> (%s, %s) px', tk{:})));
    tk = regexp(txt, 'end: (\S+ \S+) brought the spot to \([^)]*\) px, ([\d.]+) px from the middle', 'tokens', 'once');
    if ~isempty(tk) && str2double(tk{2}) > 1 && str2double(tk{2}) <= 2
        note('back to the middle at the end', sprintf('%s: %s px from the middle - fine', tk{1}, tk{2}));
    else
        add('back to the middle at the end', ~isempty(tk) && str2double(tk{2}) <= 1, ...
            ifelse(isempty(tk), 'no end line', sprintf('%s: %s px from the middle', tk{1}, tk{2})));
    end
end
ok = all(pass);
if ok
    fprintf('ALL PASSED - ready for the full run:  res = stepSizeStudy();\n');
else
    fprintf(2, '%d of %d checks FAILED (see above)\n', sum(~pass), numel(pass));
end

    function add(name, cond, detail)
        names{end + 1} = name; %#ok<SETNU>
        pass(end + 1) = logical(cond);
        if cond
            fprintf('  PASS  %-52s %s\n', name, detail);
        else
            fprintf(2, '  FAIL  %-52s %s\n', name, detail);
        end
    end

    function note(name, detail)
        % a comment: shown, but not a failure
        fprintf('  NOTE  %-52s %s\n', name, detail);
    end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end
