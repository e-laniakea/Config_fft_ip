% Generate MATLAB R2025a HDL Coder dsphdlxfrm2/FFT Verilog cores for all matrix cases.
% Runs in a single MATLAB session reading build/matrix/matlab_jobs.csv.
root = fileparts(fileparts(fileparts(mfilename('fullpath'))));
jobsFile = fullfile(root, 'build', 'matrix', 'matlab_jobs.csv');
T = readtable(jobsFile, 'TextType', 'string');
load_system('dsphdlxfrm2');

for idx = 1:height(T)
    cid     = char(T.case_id(idx));
    tag     = char(T.tag(idx));
    n_pts   = T.n_pts(idx);
    p_lanes = T.p_lanes(idx);
    win     = T.win(idx);
    scaling = T.scaling(idx);
    reorder = T.reorder(idx);
    outDir  = char(T.out_dir(idx));

    fprintf('=== [%d/%d] MATLAB HDL Coder: %s/%s (N=%d, P=%d, W=%d, Scl=%d, Reo=%d) ===\n', ...
        idx, height(T), cid, tag, n_pts, p_lanes, win, scaling, reorder);

    if ~exist(outDir, 'dir'), mkdir(outDir); end
    cd(outDir);

    mdl = sprintf('m_%d', idx);
    if bdIsLoaded(mdl), close_system(mdl, 0); end
    if exist(fullfile(outDir, [mdl '.slx']), 'file')
        delete(fullfile(outDir, [mdl '.slx']));
    end

    new_system(mdl);
    set_param(mdl, 'Solver', 'FixedStepDiscrete', 'FixedStep', '1');
    s = [mdl '/hdlfft'];
    add_block('built-in/Subsystem', s);

    for parent = {mdl, s}
        a = parent{1};
        if p_lanes > 1
            add_block('built-in/Inport', [a '/din'], 'Port', '1', ...
                'OutDataTypeStr', sprintf('fixdt(1,%d,0)', win), ...
                'SignalType', 'complex', ...
                'PortDimensions', sprintf('%d', p_lanes), ...
                'SampleTime', '1');
        else
            add_block('built-in/Inport', [a '/din'], 'Port', '1', ...
                'OutDataTypeStr', sprintf('fixdt(1,%d,0)', win), ...
                'SignalType', 'complex', ...
                'SampleTime', '1');
        end
        add_block('built-in/Inport',  [a '/vin'],  'Port', '2', ...
            'OutDataTypeStr', 'boolean', 'SampleTime', '1');
        add_block('built-in/Outport', [a '/dout'], 'Port', '1');
        add_block('built-in/Outport', [a '/vout'], 'Port', '2');
    end

    normStr = 'off';
    if scaling ~= 0
        normStr = 'on';
    end

    if p_lanes == 1
        brevStr = 'off';
        if reorder == 0
            brevStr = 'on';
        end
        add_block('dsphdlxfrm2/FFT', [s '/fftcore'], ...
            'FFTLength', sprintf('%d', n_pts), ...
            'BitReversedOutput', brevStr, ...
            'Normalize', normStr, ...
            'RoundingMethod', 'Convergent');
    else
        % Vector input (P=2,4,8): dsphdlxfrm2/FFT outputs bit-reversed order natively.
        add_block('dsphdlxfrm2/FFT', [s '/fftcore'], ...
            'FFTLength', sprintf('%d', n_pts), ...
            'BitReversedOutput', 'on', ...
            'Normalize', normStr, ...
            'RoundingMethod', 'Convergent');
    end

    for pair = {{mdl, 'hdlfft'}, {s, 'fftcore'}}
        a = pair{1}{1}; c = pair{1}{2};
        add_line(a, 'din/1', [c '/1']);
        add_line(a, 'vin/1', [c '/2']);
        add_line(a, [c '/1'], 'dout/1');
        add_line(a, [c '/2'], 'vout/1');
    end

    save_system(mdl);
    makehdl(s, 'TargetLanguage', 'Verilog', 'TargetDirectory', outDir);
    close_system(mdl, 0);
end

fprintf('ALL %d MATLAB HDL CODER CORES GENERATED SUCCESSFULLY.\n', height(T));
