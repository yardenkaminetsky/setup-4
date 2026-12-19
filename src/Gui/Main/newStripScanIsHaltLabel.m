function tf = newStripScanIsHaltLabel(label)
% Identify existing HALT controls without treating numeric/empty GUI values
% as text. This is pure label handling; it never reads or changes a device.
    tf = false;
    if isstring(label)
        label = cellstr(label(:));
    end
    if iscell(label)
        tf = any(cellfun(@newStripScanIsHaltLabel, label(:)));
        return
    end
    if ~ischar(label) || isempty(label) || ~ismatrix(label)
        return
    end
    % Character matrices and multiline labels become one character row.
    label = strjoin(cellstr(label), ' ');
    tf = ~isempty(strfind(lower(label), 'halt')); %#ok<STREMP>
end
