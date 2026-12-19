function newStripScanApplyRegion(plan)
% Results remain usable after the setup window has been closed.
    openStripScanWindow();
    setup = findall(groot, 'Type', 'figure', 'Tag', 'NV_LAB_stripScanWindow');
    apply = getappdata(setup(1), 'ApplyRegion');
    apply(plan);
end
