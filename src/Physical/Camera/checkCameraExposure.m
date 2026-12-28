function checkCameraExposure(serial)
% checkCameraExposure - a short check of the camera's exposure changes on
% the real camera (written after the MATLAB crashes of 28 Dec 2026).
% Close stedGui first and have a steady laser spot on the camera.
%
%   checkCameraExposure           % the first camera found
%   checkCameraExposure('32159')  % this camera
%
% It answers: is the exposure changed while the camera keeps running (fast,
% no stop and restart), do frames carry their own exposure, and does every
% frame after a change already have the new exposure (the brightness per ms
% stays the same when the exposure changes).

if nargin < 1, serial = ''; end
if isa(serial, 'ThorlabsCamera')
    cam = serial;                             % (tests) a camera already open
else
    cam = ThorlabsCamera(struct('serial', serial));
    cleanup = onCleanup(@() delete(cam));
end
fprintf('\nCamera %s. Finding an exposure for the spot ...\n', cam.serial);
e0 = cam.autoExpose(0.4);
fprintf('Exposure %.3g ms.\n', e0);

% 1. twenty changes, a picture after each: time per change, brightness per ms
f = [0.5 1 0.7 1.4 1 0.6 1.2 0.8 1 0.5 1.3 0.9 1 0.7 1.1 0.6 1 1.4 0.8 1];
b = NaN(size(f)); tt = NaN(size(f));
lastwarn('');
for k = 1:numel(f)
    t = tic;
    cam.setExposure(e0 * f(k));
    [~, q] = cam.spot(1);
    tt(k) = toc(t);
    b(k) = q.total / cam.exposure_ms;
end
[w, id] = lastwarn;

% 2. a recording: do frames say their exposure, and which ones are stale
cam.streamStart(4);
cam.setExposure(e0 * 0.5);
st = false(1, 10); fe = NaN(1, 10);
for k = 1:10
    [~, info] = cam.streamNext();
    st(k) = info.stale; fe(k) = info.exposure_ms;
end
cam.streamStop();
cam.setExposure(e0);

ms = 1000 * median(tt);
spread = 100 * (max(b) - min(b)) / median(b, 'omitnan');
fprintf('\n---- result ----\n');
fprintf('One exposure change + picture: %.0f ms (median). ', ms);
if strcmp(id, 'ThorlabsCamera:stale')
    fprintf('The camera ignored changes while running: it is restarted for each (as before).\n');
elseif ms < 400
    fprintf('Changed while the camera runs: OK.\n');
else
    fprintf('Slow: the camera is restarted for each change (it refused a change while running).\n');
end
if any(~isfinite(b))
    fprintf('No spot found in %d of the 20 pictures: put a steady spot on the camera and run it again.\n', nnz(~isfinite(b)));
else
    fprintf('Brightness per ms over the 20 exposures: spread %.1f%% (a few %% = OK; much more = old frames used).\n', spread);
end
if all(isfinite(fe))
    fprintf('Frames say their own exposure: yes (%s ms). Stale frames after a change: %d of 10.\n', ...
        mat2str(round(fe(1:3), 3)), nnz(st));
else
    fprintf('Frames say their own exposure: no (waiting by time instead). Stale frames after a change: %d of 10.\n', nnz(st));
end
if ~isempty(w) && ~strcmp(id, 'ThorlabsCamera:stale'), fprintf('Last warning: %s\n', w); end
end
