function ok = testDefocusCheck(seed)
% testDefocusCheck - defocusCheck offline on a model bead (no hardware).
% The model: the out-of-focus picture is the beam in the pupil (a Gaussian
% of width w, offset p, cut at the aperture's radius 1), scaled by
% r = |dz| tan(asin(NA/n)) and upside down below the focus.
%
%   ok = testDefocusCheck();      % seed 7

if nargin < 1, seed = 7; end
rng(seed);
nPass = 0; nFail = 0;
T = tan(asin(1.4 / 1.518));
M = struct('c0', [3324.6 734.6], 'z0', 4915, 'p', [0 0], 'w', 0.7, 'pk', 900, 'bg', 25, 'invert', true, ...
    'driftRate', [0 0], 'zeroCalls', []);
tM = tic;
nScan = 0;
tmp = tempname; mkdir(tmp);
common = struct('centre', M.c0 + [0.25 -0.2], 'z', M.z0, 'scanFcn', @fakeScan, 'live', false, 'outDir', tmp);

% ---------------- 1. centred beam (A) ----------------
setModel([0 0], true); r1 = defocusCheck(common);
check(startsWith(r1.verdict, 'CENTRED') && norm(r1.fit.offset) < 0.07, ...
    sprintf('A centred: %s (offset %s)', r1.verdict, mat2str(r1.fit.offset, 2)));
check(isfolder(r1.runDir) && isfile(fullfile(r1.runDir, 'planes.csv')) && isfile(fullfile(r1.runDir, 'defocus.png')) ...
    && isfile(fullfile(r1.runDir, 'summary.txt')), 'A: planes.csv, summary.txt, defocus.png saved');
check(norm(r1.focus.cw - M.c0) < 0.05, sprintf('A: the bead''s middle found at %s', mat2str(r1.focus.cw - M.c0, 2)));

% ---------------- 2. beam off-centre in +x (A) ----------------
setModel([0.3 0], true); r2 = defocusCheck(common);
check(startsWith(r2.verdict, 'OFF-CENTRE') && r2.fit.offset(1) > 0.12 && abs(r2.fit.offset(2)) < 0.07, ...
    sprintf('A off-centre +x: %s (offset %s)', r2.verdict, mat2str(r2.fit.offset, 2)));

% ---------------- 3. beam off-centre in -y (B): the lean in y ----------------
setModel([0 -0.25], true); o3 = common; o3.mode = 'B'; r3 = defocusCheck(o3);
check(startsWith(r3.verdict, 'OFF-CENTRE') && r3.fit.offset(2) < -0.1 && contains(r3.verdict, '-y') ...
    && r3.fit.lean(2) < -0.2 && abs(r3.fit.lean(1)) < 0.1 && numel(r3.planes) == 8, ...
    sprintf('B off-centre -y: %s; lean %s, %d planes', r3.verdict, mat2str(r3.fit.lean, 2), numel(r3.planes)));

% ---------------- 4. lopsided the same way above and below (detection) ----------------
setModel([0.3 0], false); r4 = defocusCheck(common);
check(startsWith(r4.verdict, 'LOPSIDED'), sprintf('same side above and below: %s', r4.verdict));

% ---------------- 5. drift during the run, centred beam ----------------
setModel([0 0], true); M.driftRate = [0.6 0];   % um per s; every model scan takes >= 0.1 s
o5 = common; o5.mode = 'B'; r5 = defocusCheck(o5);
check(r5.drift(1) > 0.3 && abs(r5.fit.lean(1)) < 0.08 && startsWith(r5.verdict, 'CENTRED'), ...
    sprintf('drift %s um: lean after drift %s, %s', mat2str(r5.drift, 2), mat2str(r5.fit.lean, 2), r5.verdict));
M.driftRate = [0 0];

% ---------------- 6. a scan with zeros is taken again ----------------
setModel([0 0], true); nScan = 0; M.zeroCalls = 2; r6 = defocusCheck(common);
check(numel(r6.planes) == 2 && nScan == 5 && startsWith(r6.verdict, 'CENTRED'), ...
    sprintf('zeros in scan 2: taken again (%d scans), %s', nScan, r6.verdict));
M.zeroCalls = [];

fprintf('\n%d passed, %d failed\n', nPass, nFail);
ok = nFail == 0;
if ok, fprintf('ALL CHECKS PASSED\n'); end
if isempty(getenv('KEEP_DEFOCUS')), try, rmdir(tmp, 's'); catch, end, else, fprintf('kept %s\n', tmp); end

    function setModel(p, invert)
        M.p = p; M.invert = invert; nScan = 0; tM = tic;
    end

    function S = fakeScan(kind, c, oo)
        assert(strcmp(kind, 'xy'));
        nScan = nScan + 1;
        if any(M.driftRate), pause(0.1 + 0.05 * rand); end
        c0 = M.c0 + toc(tM) * M.driftRate;
        hw = oo.window / 2;
        a = c(1) + linspace(-hw(1), hw(1), oo.points(1));
        b = c(2) + linspace(-hw(2), hw(2), oo.points(2));
        [X, Y] = meshgrid(a, b);
        dz = c(3) - M.z0;
        r = abs(dz) * T;
        if r < 0.4          % at the focus: a small spot
            spot = exp(-4 * log(2) * ((X - c0(1)).^2 + (Y - c0(2)).^2) / 0.35^2);
            amp = M.pk;
        else
            s = 1; if M.invert, s = sign(dz); end
            U = s * (X - c0(1)) / r; Vv = s * (Y - c0(2)) / r;
            spot = exp(-((U - M.p(1)).^2 + (Vv - M.p(2)).^2) / M.w^2) .* (U.^2 + Vv.^2 <= 1);
            g = exp(-(((-3:3) * mean(diff(a))).^2) / (2 * 0.15^2)); g = g / sum(g);
            spot = conv2(g, g, spot, 'same');
            amp = M.pk * 0.4 / r^2 * 6;
        end
        img0 = M.bg + amp * spot;
        img = max(img0 + sqrt(img0 / 5) .* randn(size(img0)), 1);
        if ismember(nScan, M.zeroCalls), img(3, 2:2:end) = 0; end
        S = struct('img', img, 'a', a, 'b', b);
    end

    function check(cond, msg)
        if cond
            nPass = nPass + 1; fprintf('  ok    %s\n', msg);
        else
            nFail = nFail + 1; fprintf('  FAIL  %s\n', msg);
        end
    end
end
