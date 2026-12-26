function difference = newStripScanTimingDelta(current, previous)
% Numeric counter snapshots; supports per-axis vectors without hardware access.
    difference = struct();
    names = fieldnames(current);
    for k = 1:numel(names)
        name = names{k};
        if isfield(previous,name) && isnumeric(current.(name)) && isnumeric(previous.(name)) && ...
                isequal(size(current.(name)),size(previous.(name)))
            difference.(name) = current.(name)-previous.(name);
        end
    end
end
