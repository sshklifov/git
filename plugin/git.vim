" vim: set sw=2 ts=2 sts=2 foldmethod=marker:

if exists('git#ExecuteOrThrow')
  finish
endif

function git#Invoke(name, ...)
  let name = expand("<SID>") .. a:name
  let P = function(name, a:000)
  return P()
endfunction

""""""""""""""""""""""""" Utils """""""""""""""""""""""""" {{{
function! git#GetBranch(...)
  let arg = get(a:000, 0, FugitiveGitDir())
  let dir = FugitiveExtractGitDir(arg)
  let dict = FugitiveExecute([dir, "branch", "--show-current"])
  if dict['exit_status'] != 0
    return ''
  endif
  return dict['stdout'][0]
endfunction

function! git#IsRepoFile(file, ...)
  let repo = a:0 > 0 ? a:1 : FugitiveWorkTree()
  if empty(repo)
    return v:false
  endif
  let repo = fnamemodify(repo, ":p")
  if repo[-1:-1] != '/'
    let repo .= '/'
  endif
  let fullname = fnamemodify(a:file, ":p")
  return strlen(fullname) >= len(repo) && fullname[:strlen(repo)-1] == repo
endfunction

function! git#ExecuteOrThrow(args, ...)
  let dict = FugitiveExecute(a:args)
  if dict['exit_status'] != 0
    let msg = get(a:000, 0, printf("Git '%s' failed!", join(a:args)))
    let errors = filter(dict['stderr'], '!empty(v:val)')
    if !empty(errors)
      call init#ShowErrors(errors)
    endif
    throw msg
  endif
  return filter(dict['stdout'], '!empty(v:val)')
endfunction

function! git#EditFugitive()
  let actual = bufname()
  let real = FugitiveReal()
  if actual != real
    let pos = getpos(".")
    exe "edit " . FugitiveReal()
    call setpos(".", pos)
  endif
endfunction

function! git#GetObjectHash()
  let ret = split(FugitiveParse()[0], ":")
  if empty(ret)
    return ""
  else
    return ret[0]
  endif
endfunction

function! git#ShowChanges(arg, num_commits)
  let arg = empty(a:arg) ? git#GetObjectHash() : a:arg
  let bpoint = git#HashOrThrow(arg .. "~" .. a:num_commits)
  let range = printf('%s..%s', bpoint, arg)
  let files = git#ExecuteOrThrow(["diff", "--name-only", range])

  let repo = FugitiveWorkTree() .. '/'
  call map(files, 'repo .. v:val')

  sp
  let fugitive_objects = []
  for file in files
    let url = FugitiveFind(printf("%s:%s", arg, file))
    let nr = bufadd(url)
    call add(fugitive_objects, url)
    call setbufvar(nr, 'commitish', bpoint)
  endfor
  quit

  call qutil#SetQuickfix(fugitive_objects, 'Changes')
  let g:git_review_stack = [getqflist()]
endfunction

function! git#NextContext(reverse)
  call search('^\(@@ .* @@\|[<=>|]\{7}[<=>|]\@!\)', a:reverse ? 'bW' : 'W')
endfunction

function! git#ContextMotion()
  call s:Context(v:false)
  let end = line('.')
  call s:Context(v:true)
  exe printf("normal V%dG", end)
endfunction

function! s:SearchOrStay(pat, flags)
  if getline('.') !~ a:pat
    call search(a:pat, a:flags)
  endif
endfunction

function! git#OursOrTheirs()
  if getline('.') =~ '=\{7\}'
    echo "Ambiguous context!"
    return
  endif
  let view = winsaveview()
  call s:SearchOrStay('[<=>]\{7}', 'bW')

  if getline('.') =~ '<\{7}'
    delete _
    call s:SearchOrStay('=\{7}', 'W')
    let firstline = line('.')
    call s:SearchOrStay('>\{7}', 'W')
    let lastline = line('.')
    exe printf("%d,%ddelete _", firstline, lastline)
  elseif getline('.') =~ '=\{7}'
    let lastline = line('.')
    call s:SearchOrStay('<\{7}', 'bW')
    let firstline = line('.')
    exe printf("%d,%ddelete _", firstline, lastline)
    call s:SearchOrStay('>\{7}', 'W')
    delete _
  else
    echo "Not inside conflict!"
    call winrestview(view)
  endif
endfunction

""}}}

""""""""""""""""""""""""" Diff open """""""""""""""""""""""""" {{{
function! git#DiffWinid()
  " Load all windows in tab
  let winids = gettabinfo(tabpagenr())[0]["windows"]
  let winfos = map(winids, "getwininfo(v:val)[0]")
  " Ignore quickfix
  let winfos = filter(winfos, "v:val.quickfix != 1")

  " Consider two way diffs only
  if len(winfos) != 2
    return -1
  endif
  " Both buffers should have 'diff' set
  if win_execute(winfos[0].winid, "echon &diff") != "1" || win_execute(winfos[1].winid, "echon &diff") != "1"
    return -1
  endif
  " Consider diffs comming from fugitive plugin only
  if bufname(winfos[0].bufnr) =~# "^fugitive:///"
    return winfos[0].winid
  endif
  if bufname(winfos[1].bufnr) =~# "^fugitive:///"
    return winfos[1].winid
  endif
  return -1
endfunction

function! git#CanStartDiff()
  " Load all windows in tab
  let winids = gettabinfo(tabpagenr())[0]["windows"]
  let winfos = map(winids, "getwininfo(v:val)[0]")
  " Ignore quickfix
  let winfos = filter(winfos, "v:val.quickfix != 1")
  " Only a single file can be opened
  if len(winfos) != 1
    return 0
  endif
  " Must exist on disk (or fugitive object)
  let bufnr = winfos[0].bufnr
  let name = bufname(bufnr)
  if name[:11] != "fugitive:///" && !filereadable(name)
    return 0
  endif
  " Must be inside git
  return !empty(FugitiveGitDir(bufnr))
endfunction

function! git#DiffToggle()
  let winid = git#DiffWinid()
  if winid >= 0
    let bufnr = getwininfo(winid)[0].bufnr
    if getbufvar(bufnr, '&mod') == 1
      echo "No write since last change"
      return
    endif
    let name = bufname(bufnr)
    let commitish = split(FugitiveParse(name)[0], ":")[0]
    " Memorize the last diff commitish for the buffer
    call setbufvar(bufnr, 'commitish', commitish)
    " Close fugitive window
    call win_gotoid(winid)
    quit
  elseif git#CanStartDiff()
    cclose
    let was_winid = win_getid()
    if exists("b:commitish") && b:commitish != "0"
      exe "lefta Gdiffsplit " . b:commitish
    else
      exe "lefta Gdiffsplit"
    endif
    " Let 'dp' drop reviewed hunks, the commit blob is never written anyway
    " TODO the dropped hunks are gone once the diff closes, maybe keep them
    if exists("g:git_review_stack")
      call win_execute(git#DiffWinid(), "setlocal modifiable noreadonly")
    endif
    call win_gotoid(was_winid)
  endif
endfunction
""}}}

""""""""""""""""""""""""" Diff mappings """""""""""""""""""""""""" {{{
function! git#DiffOtherExecute(cmd)
  let winids = gettabinfo(tabpagenr())[0]['windows']
  if winids[0] != win_getid()
    call win_gotoid(winids[0])
    exe a:cmd
    call win_gotoid(winids[1])
  else
    call win_gotoid(winids[1])
    exe a:cmd
    call win_gotoid(winids[0])
  endif
endfunction

function! git#DiffToggleMaps()
  if v:option_new
    " Diff put
    nnoremap <expr> dp init#Operator("diffput", 1)
    nnoremap <expr> dP init#Operator("diffput", 0)
    " Diff get
    nnoremap <expr> do init#Operator("diffget", 1)
    nnoremap <expr> dO init#Operator("diffget", 0)
    " Undoing diffs
    nnoremap dpu <cmd>call git#DiffOtherExecute("undo")<CR>
    " Saving diffs
    nnoremap dpw <cmd>call git#DiffOtherExecute("write")<CR>
    " Good ol' regular diff commands
    nnoremap dpp dp
    nnoremap doo do
    " Visual mode
    vnoremap dp :diffput<CR>
    vnoremap do :diffget<CR>
  else
    let normal_list = ["dp", "dP", "do", "dO", "dpu", "dpw", "dpp", "dpp"]
    for bind in normal_list
      silent! "nunmap " . bind
    endfor
    " Visual mode
    silent! vunmap dp
    silent! vunmap do
  endif
endfunction
""}}}

""""""""""""""""""""""""" Utils that throw """""""""""""""""""""""""" {{{
function! git#InsideGitOrThrow()
  let dict = FugitiveExecute(["status"])
  if dict['exit_status'] != 0
    throw "Not inside repo!"
  endif
endfunction

function! git#IsClean(...)
  let arg = get(a:000, 0, FugitiveGitDir())
  let dir = FugitiveExtractGitDir(arg)
  let dict = FugitiveExecute([dir, "status", "--porcelain"])
  return dict['exit_status'] == 0 && dict['stdout'] == ['']
endfunction

function! git#CleanOrThrow(...)
  if a:0 > 0
    let clean = git#IsClean(a:1)
  else
    let clean = git#IsClean()
  endif

  if !clean
    call git#UpdateSubmodule()
  endif

  if a:0 > 0
    let clean = git#IsClean(a:1)
  else
    let clean = git#IsClean()
  endif

  if !clean
    throw "Work tree not clean"
  endif
endfunction

function! git#IsStaged(...)
  let arg = get(a:000, 0, FugitiveGitDir())
  let dir = FugitiveExtractGitDir(arg)
  let dict = FugitiveExecute([dir, "diff", "--quiet"])
  return dict['exit_status'] == 0
endfunction

function! git#StagedOrThrow(...)
  if a:0 > 0
    let clean = git#IsStaged(a:1)
  else
    let clean = git#IsStaged()
  endif

  if !clean
    call git#UpdateSubmodule()
  endif

  if a:0 > 0
    let clean = git#IsStaged(a:1)
  else
    let clean = git#IsStaged()
  endif

  if !clean
    throw "Unstaged changes!"
  endif
endfunction

function! git#GetBranchOrThrow()
  let output = git#ExecuteOrThrow(["rev-parse", "--abbrev-ref", "HEAD"], "Not inside repo!")
  return output[0]
endfunction

function! git#UpdateSubmodule(...)
  let arg = get(a:000, 0, FugitiveGitDir())
  let dir = FugitiveExtractGitDir(arg)
  return FugitiveExecute([dir, "submodule", "update", "--init", "--recursive"])
endfunction

function! git#BranchOrThrow(arg)
  call git#CleanOrThrow()
  call git#ExecuteOrThrow(["checkout", a:arg], "Failed to checkouot " .. a:arg)
  call git#UpdateSubmodule()
endfunction

function! git#GetRefs(ref_prefix, arg, ...)
  let opt_arg = get(a:000, 0, FugitiveGitDir())
  let dir = FugitiveExtractGitDir(opt_arg)
  let dict = FugitiveExecute([dir, 'for-each-ref', '--format=%(refname)'])
  if dict['exit_status'] != 0
    return []
  endif
  let refs = dict['stdout']
  let prefix_len = strlen(a:ref_prefix)
  call filter(refs, 'v:val[:prefix_len-1] == a:ref_prefix')
  call map(refs, 'v:val[prefix_len:]')
  call filter(refs, 'stridx(v:val, a:arg) >= 0')
  return refs
endfunction

function! git#GetMasterOrThrow(remote)
  " TODO make candidates configurable
  if a:remote
    let refs_dir = 'refs/remotes/'
    let candidates = ['origin/obsidian-master', 'origin/master', 'origin/main']
  else
    let refs_dir = 'refs/heads/'
    let candidates = ['obsidian-master', 'master', 'main']
  endif
  let branches = git#GetRefs(refs_dir, 'ma')
  for candidate in candidates
    if index(branches, candidate) >= 0
      return candidate
    endif
  endfor
  throw "Failed to determine mainline."
endfunction

function! git#HashOrThrow(commitish, ...)
  let arg = get(a:000, 0, FugitiveGitDir())
  let dir = FugitiveExtractGitDir(arg)
  let msg = "Failed to parse " .. a:commitish
  let output = git#ExecuteOrThrow([dir, "rev-parse", a:commitish], msg)
  return output[0]
endfunction

function! git#BranchCommitsOrThrow(branch, main)
  let range = printf("%s..%s", a:main, a:branch)
  let cmd = ["log", range, "--pretty=format:%H"]
  return git#ExecuteOrThrow(cmd, "Revision range failed!")
endfunction

function! git#CommonParentOrThrow(branch, main)
  let range = git#BranchCommitsOrThrow(a:branch, a:main)
  if empty(range)
    " 'branch' and 'main' are the same commits
    return a:main
  endif
  let branch_first = range[-1]
  " Go 1 back to find the common commit
  let msg = "Failed to go back 1 commit from " . branch_first
  let output = git#ExecuteOrThrow(["rev-parse", branch_first . "~1"], msg)
  return output[0]
endfunction

function! git#RefExistsOrThrow(commit)
  let msg = "Unknown ref to git: " . a:commit
  call git#ExecuteOrThrow(["show", a:commit], msg)
endfunction
""}}}

""""""""""""""""""""""""" Commands """""""""""""""""""""""""" {{{
function! git#GetUnstaged()
  let dict = FugitiveExecute(["ls-files", "--exclude-standard", "--modified"])
  if dict['exit_status'] != 0
    return []
  endif
  let files = filter(dict['stdout'], "!empty(v:val)")
  if empty(files)
    return []
  endif
  " Git reports these duplicated sometimes
  call uniq(sort(files))
  return map(files, "FugitiveFind(v:val)")
endfunction

function! UnstagedCompl(ArgLead, CmdLine, CursorPos)
  if a:CursorPos < len(a:CmdLine)
    return []
  endif
  return git#GetUnstaged()->qutil#FileCompletionPass(a:ArgLead)
endfunction

function! git#GetUntracked()
  let dict = FugitiveExecute(["ls-files", "--exclude-standard", "--others"])
  if dict['exit_status'] != 0
    return []
  endif
  let files = filter(dict['stdout'], "!empty(v:val)")
  if empty(files)
    return []
  endif
  return map(files, "FugitiveFind(v:val)")
endfunction

function! UntrackedCompl(ArgLead, CmdLine, CursorPos)
  if a:CursorPos < len(a:CmdLine)
    return []
  endif
  return s:GetUntracked(bang)->qutil#FileCompletionPass(a:ArgLead)
endfunction

function! git#OpenBranchBufferOrThrow(cb)
  let cmd = ["for-each-ref", "--sort=-committerdate", "refs/heads/", "--format=%(refname:short)"]
  let branches = git#ExecuteOrThrow(cmd)
  call qutil#CreateOneShotQuickfix(branches, 'Branches', a:cb)
endfunction

function! git#SelectBranch(branch)
  try
    call git#BranchOrThrow(a:branch)
  catch
    echo v:exception
  endtry
endfunction

function! git#BranchCommand(args)
  try
    call git#CleanOrThrow()
    if empty(a:args)
      call git#OpenBranchBufferOrThrow('git#SelectBranch')
    else
      call git#BranchOrThrow(a:args)
    endif
  catch
    echo v:exception
  endtry
endfunction

function! git#TrackBranch(bang, branch, ...)
  let git_dir = get(a:000, 0, FugitiveGitDir())
  let args =[git_dir, "branch", "--track", a:branch] 
  if !empty(a:bang)
    call add(args, "--force")
  endif
  call add(args, "origin/" .. a:branch)
  call git#ExecuteOrThrow(args)
endfunction

function! BranchCompl(ArgLead, CmdLine, CursorPos)
  if a:CursorPos < len(a:CmdLine)
    return []
  endif
  return git#GetRefs('refs/heads/', a:ArgLead)
endfunction

function! git#PullCommand(bang)
  try
    let submodules = git#ExecuteOrThrow(["submodule", "update", "--init", "--recursive"], "Submodule update failed")

    let branch = FugitiveHead()
    let args = ["fetch", "origin", branch]
    call git#ExecuteOrThrow(args, "Failed to fetch!")

    if empty(a:bang)
      const range = printf("%s..origin/%s", branch, branch)
    else
      let master = git#GetMasterOrThrow(v:false)
      call git#ExecuteOrThrow(args, "Failed to fetch!")
      let args = ["fetch", "origin", master]
      const range = printf("origin/%s..origin/%s", master, branch)
    endif
    let args = ["log", "--pretty=format:%h", range]
    const commits = git#ExecuteOrThrow(args, "Failed to log changes!")

    if len(commits) <= 0
      if len(submodules) <= 0
        echo "No changes."
      else
        echo "Submodules updated."
      endif
      return
    endif

    if !empty(a:bang)
      let args = ["reset", "--hard", "origin/" .. branch]
      let msg = "Force reset failed. Dirty repo?"
    else
      let args = ["merge", "--ff-only", "origin/" .. branch]
      let msg = "Merge failed. Conflicts?"
    endif
    call git#ExecuteOrThrow(args, msg)
    exe printf("G log -n %d %s", len(commits), commits[0])
    echo printf("Total %d commits", len(commits))
  catch
    echo v:exception
  endtry
endfunction

function! git#PushCommand(bang)
  try
    call git#InsideGitOrThrow()
    if !empty(a:bang)
      call git#ExecuteOrThrow(["push", "--force", "origin", "HEAD"])
    else
      call git#CleanOrThrow()
      call git#ExecuteOrThrow(["push", "origin", "HEAD"])
    endif
    echo "Up to date with origin."
    return v:true
  catch
    echo v:exception
    return v:false
  endtry
endfunction

function! git#OriginCompl(ArgLead, CmdLine, CursorPos)
  if a:CursorPos < len(a:CmdLine)
    return []
  endif
  if !git#IsClean()
    return []
  endif

  call FugitiveExecute(['fetch', 'origin'])
  return git#GetRefs('refs/remotes/origin/', a:ArgLead)
endfunction

function! git#FetchCompl(ArgLead, CmdLine, CursorPos)
  if a:CursorPos < len(a:CmdLine)
    return []
  endif
  call FugitiveExecute(['fetch', 'origin'])
  return git#GetRefs('refs/remotes/origin/', a:ArgLead)
endfunction

function! git#RecentRefs(max_refs)
  let max_refs = a:max_refs
  if type(max_refs) == v:t_number
    let max_refs = string(max_refs)
  endif
  let dict = FugitiveExecute(["reflog", "-n", max_refs, "--pretty=format:%H"])
  if dict['exit_status'] != 0
    return []
  endif
  let hashes = init#Unique(dict['stdout'])
  let dict = FugitiveExecute(["name-rev", "--annotate-stdin", "--name-only"], #{stdin: hashes})
  if dict['exit_status'] != 0
    return []
  endif
  let refs = dict['stdout']
  call filter(refs, "!empty(v:val)")
  return refs
endfunction

function! ReflogCompl(ArgLead, CmdLine, CursorPos)
  if a:CursorPos < len(a:CmdLine)
    return []
  endif
  let refs = git#RecentRefs(30)
  call filter(refs, "stridx(v:val, a:ArgLead) >= 0")
  return refs[1:]
endfunction

function! git#DangleCommand()
  let refs = git#RecentRefs(100)
  call filter(refs, 'v:val =~# "^\\x*$"')
  call qutil#CreateCustomQuickfix(refs, 'Dangling commits', 'git#ShowDanglingCommit')
endfunction

function! git#ShowDanglingCommit()
  let ns = nvim_create_namespace('dangling_commits')
  call nvim_buf_set_extmark(bufnr(), ns, line('.') - 1, 0, #{line_hl_group: "Conceal"})
  exe "G log " .. getline(".")
endfunction

function! git#BaselineOrThrow(...)
  let arg = get(a:000, 0, '')
  call git#InsideGitOrThrow()
  " Determine main branch
  let head = git#HashOrThrow("HEAD")
  let mainline = empty(arg) ? git#GetMasterOrThrow(v:true) : arg
  call git#RefExistsOrThrow(mainline)
  return git#CommonParentOrThrow(head, mainline)
endfunction

function! git#SquashCommand()
  try
    let bpoint = git#BaselineOrThrow()
    exe "Git rebase -i " .. bpoint
  catch
    echom v:exception
  endtry
endfunction

function! git#GoToMaster()
  let main = git#GetMasterOrThrow(v:false)
  call git#BranchCommand(main)
  const nobang = ""
  call git#PullCommand(nobang)
endfunction
""}}}

""""""""""""""""""""""""" Rebase """""""""""""""""""""""""" {{{
function! git#IsRebasing()
  if git#IsCherryPicking()
    return v:false
  endif

  let dir = FugitiveGitDir() .. "/rebase-merge"
  if isdirectory(dir)
    return v:true
  endif
  let dir = FugitiveGitDir() .. "/rebase-apply"
  return isdirectory(dir)
endfunction

function! git#IsCherryPicking()
  let file = FugitiveGitDir() .. "/CHERRY_PICK_HEAD"
  return filereadable(file)
endfunction

function! git#GetConflicts()
  let dict = FugitiveExecute(["diff", "--name-only", "--diff-filter=U"])
  if dict['exit_status'] != 0
    call init#ShowErrors(dict['stderr'])
    throw "Failed to get conflicts"
  endif
  let conflicts = filter(dict['stdout'], '!empty(v:val)')
  return init#Unique(conflicts)
endfunction

" The '<<<<<<<', separator and '>>>>>>>' lines of the conflict under the cursor.
" With diff3 the separator is '|||||||', that is where our side ends
function! git#GetHunkRangeAtCursor()
  let view = winsaveview()
  call s:SearchOrStay('<\{7}', 'bW')
  let start = getline('.') =~ '<\{7}' ? line('.') : 0
  call s:SearchOrStay('>\{7}', 'W')
  let finish = getline('.') =~ '>\{7}' ? line('.') : 0
  call winrestview(view)
  if !start || !finish || view.lnum < start || view.lnum > finish
    return []
  endif
  let middle = start + match(getline(start, finish), '^[|=]\{7}')
  return middle > start ? [start, middle, finish] : []
endfunction

function! s:RebaseCommand(args)
  if git#IsRebasing() || git#IsCherryPicking()
    let conflicts = git#GetConflicts()
    if empty(conflicts)
      echo "Rebase in progress (no conflicts)."
    else
      echo "Rebase in progress..."
      call s:ShowConflicts(conflicts)
    endif
    return
  endif
  try
    let main = empty(a:args) ? git#GetMasterOrThrow(v:false) : a:args
    call git#ExecuteOrThrow(["fetch", "origin", main])
  catch
    echo v:exception
    return
  endtry
  let dict = FugitiveExecute(["rebase", "origin/" .. main])
  if dict['exit_status'] == 0
    echo "Rebased onto fresh origin/"  .. main
  else
    echo "Conflicts in progress."
    call s:Conflicts()
  endif
endfunction

" TODO no way to call it now...
    " call function("s:Conflicts" .. a:args)()

function! s:ConflictsAbort()
  let res = input("Are you sure? (y/n) ")
  if res == 'y'
    if git#IsCherryPicking()
      Git cherry-pick --abort
    elseif git#IsRebasing()
      Git rebase --abort
    else
      echo "Not rebasing or cherry picking"
    endif
  endif
endfunction

function! s:ConflictsContinue()
  call git#StagedOrThrow()
  if git#IsCherryPicking()
    Git cherry-pick --continue
  elseif git#IsRebasing()
    Git rebase --continue
  else
    echo "Not rebasing or cherry picking"
  endif
endfunction

function! s:Conflicts()
  let conflicts = git#GetConflicts()
  call s:ShowConflicts(conflicts)
endfunction

function! s:ShowConflicts(conflicts)
  let items = []
  for file in a:conflicts
    let lines = readfile(file)
    let matches = matchstrlist(lines, '<\{7}')
    let items += map(matches, '#{filename: file, lnum: v:val.idx + 1, col: 1, text: lines[v:val.idx] }')
  endfor
  call qutil#SetQuickfix(items, 'Conflicts')
endfunction

function s:ConflictsDiffHead()
  call git#EditFugitive()
  let b:commitish = "HEAD"
  call git#DiffToggle()
endfunction

function! s:ConflictsDiffTopic()
  const commitish = "REBASE_HEAD"
  const name = FugitiveReal()
  let url = FugitiveFind(printf("%s:%s", commitish, name))
  exe "drop " .. url
  let b:commitish = commitish .. "~1"
  call git#DiffToggle()
endfunction

function! s:ConflictsDiffMain()
  let range = git#GetHunkRangeAtCursor()
  if empty(range)
    echo "Place cursor inside hunk."
    return
  endif
  let [start, middle, finish] = range

  " Only the HEAD side came from main. An empty one means main dropped lines there
  if middle > start + 1
    let spans = [[start + 1, middle - 1]]
  else
    let around = filter([start - 1, finish + 1], 'v:val >= 1 && v:val <= line("$")')
    let spans = map(around, '[v:val, v:val]')
  endif
  if empty(spans)
    echo "Nothing around the hunk to blame."
    return
  endif

  " Blame the buffer as a child of main, so replayed commits never show up
  let main = git#GetMasterOrThrow(v:true)
  let cmd = ["blame", "--line-porcelain", "--contents", "-", main]
  for [first, last] in spans
    call extend(cmd, ["-L", first .. "," .. last])
  endfor
  call extend(cmd, ["--", FugitiveReal()])
  let dict = FugitiveExecute(cmd, #{stdin: getline(1, '$') + ['']})
  if dict.exit_status != 0
    return init#ShowErrors(dict.stderr)
  endif
  let [commitish, path] = s:NewestBlamed(dict.stdout)
  if empty(commitish)
    echo "No commits match the range!"
    return
  endif
  let url = FugitiveFind(printf("%s:%s", commitish, path))
  exe "drop " .. url
  let b:commitish = commitish .. "~1"
  call git#DiffToggle()
endfunction

" The newest commit in 'git blame --line-porcelain' output, with its path there
function! s:NewestBlamed(lines)
  let [newest, newest_time] = [['', ''], -1]
  let [hash, time] = ['', 0]
  for line in a:lines
    if line =~# '^\x\{40} '
      let hash = line[:39]
    elseif line =~# '^committer-time '
      let time = str2nr(line[15:])
    elseif line =~# '^filename ' && hash !~# '^0\+$' && time > newest_time
      let [newest, newest_time] = [[hash, line[9:]], time]
    endif
  endfor
  return newest
endfunction

function ConflictsCompl(ArgLead, CmdLine, CursorPos)
  if a:CursorPos < len(a:CmdLine)
    return []
  endif
  let items = ["Abort", "Continue", "DiffHead", "DiffTopic", "DiffMain"]
  return filter(items, 'stridx(v:val, a:ArgLead) >= 0')
endfunction

""}}}

""""""""""""""""""""""""" Review """"""""""""""""""""""""""" {{{
function! git#Review(bang, arg)
  try
    " Refresh current state of review, only a bang starts over
    if exists("g:git_review_stack")
      if empty(a:bang)
        let items = g:git_review_stack[-1]
        call qutil#SetQuickfix(items, "Review")
        echo "Review in progress, refreshing quickfix..."
        return
      endif
      unlet g:git_review_stack
    endif

    " A plain number is that many commits back from HEAD
    if a:arg =~# '^\d\+$'
      let bpoint = git#HashOrThrow("HEAD~" .. a:arg)
    else
      let bpoint = git#BaselineOrThrow(a:arg)
    endif
    " Load files for review.
    " If possible, make the diff windows editable by not passing a ref to fugitive
    if get(a:, "arg", "") == "HEAD"
      exe "Git difftool --name-only"
      let commitish = "0"
    else
      exe "Git difftool --name-only " . bpoint
      let commitish = bpoint
    endif
    let items = s:TrackedItems(commitish) + s:UntrackedItems(commitish)
    if empty(items)
      echo "Nothing to show."
      cclose
    else
      call sort(items, {a, b -> get(a, "order", 0) - get(b, "order", 0)})
      call qutil#SetQuickfix(items, "Review")
      let g:git_review_stack = [items]
      cc 1
    endif
  catch
    echo v:exception
  endtry
endfunction

" The files the diff itself reports, counted by git. One numstat line per file,
" in the order they were listed in.
function! s:TrackedItems(commitish)
  let items = getqflist()
  if empty(items)
    return []
  endif
  call map(copy(items), 'setbufvar(v:val.bufnr, "commitish", a:commitish)')

  " Nothing is passed to fugitive for an editable diff, git still wants a ref
  const commitish = a:commitish == "0" ? "HEAD" : a:commitish
  let cmd = ["diff", "--numstat", commitish, '--']
  call extend(cmd, map(copy(items), 'bufname(v:val.bufnr)'))

  let changes = git#ExecuteOrThrow(cmd)
  for idx in range(len(changes))
    if !empty(changes[idx])
      let [added, deleted; _] = split(changes[idx])
      let items[idx].text = printf('%s insertions(+), %s deletions(-)', added, deleted)
      let items[idx].order = added + deleted
    endif
  endfor
  return items
endfunction

" No diff ever mentions an untracked file, so it is counted whole. It diffs
" against an empty side, which reads as the new file it is.
function! s:UntrackedItems(commitish)
  let items = []
  for file in git#GetUntracked()
    let lines = len(readfile(file))
    call add(items, #{bufnr: bufadd(file), lnum: 1, col: 1, order: lines,
          \ text: printf('%d insertions(+), 0 deletions(-)', lines)})
  endfor
  call map(copy(items), 'setbufvar(v:val.bufnr, "commitish", a:commitish)')
  return items
endfunction

function! git#CompleteFile()
  " Close diff
  if git#DiffWinid() >= 0
    call git#DiffToggle()
  endif

  const review_mode = exists("g:git_review_stack")
  if !review_mode
    " Outside a review, drop the entry we are standing on
    const idx = getqflist(#{idx: 0}).idx
    if idx == 0
      " An empty list has no entry to stand on
      echo "Nothing to complete"
      return
    endif
    const title = getqflist(#{title: 0}).title
    let items = getqflist()
    call remove(items, idx - 1)
    if empty(items)
      call qutil#CloseQuickfix()
      echo "Completed"
      return
    endif
    " Select the next entry
    call setqflist([], 'r', #{title: title, items: items,
          \ idx: min([idx, len(items)])})
    return
  endif

  let new_items = copy(g:git_review_stack[-1])
  call filter(new_items, "v:val.bufnr != bufnr()")
  call add(g:git_review_stack, new_items)
  const completed = empty(new_items)
  if !completed
    call qutil#SetQuickfix(new_items, "Review")
    cc
    return
  endif

  unlet g:git_review_stack
  call init#Warn("Review completed")
endfunction

function! git#PostponeFile()
  if !exists("g:git_review_stack")
    echo "Start a review first"
    return
  endif
  let list = g:git_review_stack[-1]
  let nrs = map(copy(list), "v:val.bufnr")
  let idx = index(nrs, bufnr())
  if idx < 0
    return
  endif
  let item = remove(list, idx)
  call add(list, item)

  " Close diff
  if git#DiffWinid() >= 0
    call git#DiffToggle()
  endif
  " Refresh quickfix
  call qutil#SetQuickfix(list, "Review")
  cc
endfunction

function! git#UncompleteFiles()
  if !exists("g:git_review_stack")
    echo "Start a review first"
    return
  endif
  if len(g:git_review_stack) > 1
    call remove(g:git_review_stack, -1)
    let items = g:git_review_stack[-1]
    call qutil#SetQuickfix(items, "Review")
  endif
endfunction
""}}}

""""""""""""""""""""""""" Pickaxe """"""""""""""""""""""""""" {{{
function! git#Pickaxe(keyword)
  try
    call git#InsideGitOrThrow()
    " Determine branch.
    let head = git#HashOrThrow("HEAD")
    let mainline = git#GetMasterOrThrow(v:false)
    let commits = git#BranchCommitsOrThrow(head, mainline)
    " Add a fake commit for unstanged changes
    call add(commits, "0000000000000000000000000000000000000000")
    " Get changed files.
    let cmd = ["diff", "HEAD~" .. len(commits), "--name-only"]
    let files = git#ExecuteOrThrow(cmd, "Collecting changed files failed!")
    call map(files, 'FugitiveFind(v:val)')
    " Run git bame on each file
    let output = []
    for file in files
      let dict = FugitiveExecute(["blame", "-p", "--", file])
      if dict['exit_status'] != 0
        " File might have been deleted
        continue
      endif
      let blame = dict['stdout']
      let idx = 0
      while idx < len(blame)
        if blame[idx] =~# '^\x\{40\}'
          let [_, commit, orig_lnum, lnum; _] = matchlist(blame[idx], '\(\x*\) \(\d*\) \(\d*\)')
          if index(commits, commit) >= 0
            while blame[idx][0] != "\t"
              let idx += 1
            endwhile
            if stridx(blame[idx], a:keyword) >= 0
              call add(output, #{filename: file, lnum: lnum, text: blame[idx][1:]})
            endif
          endif
        endif
        let idx += 1
      endwhile
    endfor
    call qutil#SetQuickfix(output, 'Pickaxe')
  catch
    echo v:exception
  endtry
endfunction

function! git#PickaxeTimeline(keyword)
  let output = []
  try
    let files = git#ExecuteOrThrow(["grep", "-l", a:keyword])
    for file in files
      let blame = git#ExecuteOrThrow(["blame", "-p", "--", file])
      let idx = 0
      while idx < len(blame)
        if blame[idx] =~# '^\x\{40\}'
          let [_, commit, lnum; _] = matchlist(blame[idx], '\(\x*\) \d* \(\d*\)')
            while blame[idx][0] != "\t"
              let idx += 1
            endwhile
            if stridx(blame[idx], a:keyword) >= 0
              call add(output, #{filename: file, lnum: lnum, text: blame[idx][1:], commit: commit})
            endif
        endif
        let idx += 1
      endwhile
    endfor
    let commit_order = git#ExecuteOrThrow(["rev-list", "--first-parent", "HEAD"])
    let commit_index = #{}
    for i in range(len(commit_order))
      let commit_index[commit_order[i]] = i
    endfor
    call sort(output, {a, b -> commit_index[a.commit] - commit_index[b.commit]})
    call qutil#SetQuickfix(output, 'Pickaxe')
  endtry
endfunction
""}}}

""""""""""""""""""""""""" Search """"""""""""""""""""""""""" {{{
" Every changed line matching the pattern, from all commits that touched one.
" With a bang the entries land in the commit diff instead of in the file
function! git#Search(bang, args)
  let [extra, pattern] = s:SearchArgs(a:args)
  if empty(pattern)
    echo "No pattern"
    return
  endif

  " \x01 marks commits, a bare hash could also be a patch line
  let cmd = ["-c", "diff.noprefix=false", "-c", "core.quotepath=false", "log",
        \ "-i", "-G" .. pattern, "-p", "-U0", "--no-color", "--no-ext-diff",
        \ "--format=%x01%H%x01%P"] + extra
  try
    let lines = git#ExecuteOrThrow(cmd, "Bad pattern: " .. pattern)
    let items = s:SearchItems(lines, pattern)
    if !empty(a:bang)
      let items = s:SearchInDiff(items)
    endif
    call qutil#SetQuickfix(items, 'Search')
  catch
    echo v:exception
  endtry
endfunction

" Flags accepted before the pattern, mapped to whether they take a value
let s:search_flags = {
      \ '--author': v:true, '--committer': v:true,
      \ '--since': v:true, '--until': v:true,
      \ '--grep': v:true, '--diff-filter': v:true, '--max-count': v:true,
      \ '--all': v:false, '--reverse': v:false,
      \ '--no-merges': v:false, '--first-parent': v:false}

" Swallow the flags, whatever is left over is the pattern. Both spellings end up
" as one word, git takes no value of its own after '--since=1 year ago'
function! s:SearchArgs(args)
  let words = s:SearchWords(a:args)
  let extra = []
  while !empty(words) && has_key(s:search_flags, matchstr(words[0], '^[^=]*'))
    let flag = remove(words, 0)
    if flag !~# '=' && s:search_flags[flag] && !empty(words)
      let flag ..= '=' .. remove(words, 0)
    endif
    call add(extra, substitute(flag, '["'']\|\\\(.\)', '\1', 'g'))
  endwhile
  return [extra, join(words)]
endfunction

" Same shape fugitive splits ':Git' arguments with, minus its expansion pass.
" Expanding is what makes ':Gclog -S init#Sshterm' search for the wrong thing
function! s:SearchWords(args)
  let words = []
  let rest = a:args
  while rest =~# '\S'
    let word = matchstr(rest, '^\s*\%("\%([^"]\|""\|\\"\)*"\|''[^'']*''\|\\.\|\S\)\+')
    let rest = strpart(rest, len(word))
    call add(words, trim(word))
  endwhile
  return words
endfunction

function! GsCompl(ArgLead, CmdLine, CursorPos)
  return filter(keys(s:search_flags), 'stridx(v:val, a:ArgLead) == 0')
endfunction

" Move the entries onto the commit itself, at the line inside its diff. Both list
" the changed lines in the same order, so scanning forward keeps them in step
function! s:SearchInDiff(items)
  let [objects, scans] = [#{}, #{}]
  for item in a:items
    let nr = bufadd(FugitiveFind(item.commit))
    if !has_key(objects, item.commit)
      call bufload(nr)
      let objects[item.commit] = getbufline(nr, 1, '$')
      let scans[item.commit] = 0
    endif
    " A different diff algorithm can group the change otherwise, leave those be
    let idx = indexof(objects[item.commit], 'v:val ==# item.patch',
          \ #{startidx: scans[item.commit]})
    if idx < 0
      continue
    endif
    let scans[item.commit] = idx + 1

    call remove(item, 'filename')
    let [item.bufnr, item.lnum] = [nr, idx + 1]
    let item.module = printf('%s:%s %s', strpart(item.commit, 0, 8), item.path,
          \ item.patch[0])
  endfor
  return a:items
endfunction

" Removed lines are reported in the parent, the last commit still holding them
function! s:SearchItems(lines, pattern)
  let items = []
  let [hash, parent] = ['', '']
  let [old_path, new_path] = ['', '']
  let [old_lnum, new_lnum] = [0, 0]
  " A removed '-- foo' reads '--- foo', so file names only count before a hunk
  let in_hunk = v:false

  for line in a:lines
    if line[0] == "\x01"
      let [hash, parents] = split(line, "\x01", v:true)[1:]
      let parent = get(split(parents), 0, '')
      let in_hunk = v:false
    elseif line =~# '^diff --git '
      let in_hunk = v:false
    elseif !in_hunk && line =~# '^--- '
      let old_path = matchstr(line, '^--- a/\zs.*')
    elseif !in_hunk && line =~# '^+++ '
      let new_path = matchstr(line, '^+++ b/\zs.*')
    elseif line =~# '^@@ '
      let hunk = matchlist(line, '^@@ -\(\d\+\)\%(,\d\+\)\= +\(\d\+\)')
      let [old_lnum, new_lnum] = [str2nr(hunk[1]), str2nr(hunk[2])]
      let in_hunk = v:true
    elseif in_hunk && line[0] == '-'
      if line[1:] =~? a:pattern && !empty(parent) && !empty(old_path)
        call add(items, #{filename: FugitiveFind(parent .. ':' .. old_path),
              \ lnum: old_lnum, col: 1, text: line[1:],
              \ module: printf('%s:%s -', strpart(parent, 0, 8), old_path),
              \ commit: hash, patch: line, path: old_path})
      endif
      let old_lnum += 1
    elseif in_hunk && line[0] == '+'
      if line[1:] =~? a:pattern && !empty(new_path)
        call add(items, #{filename: FugitiveFind(hash .. ':' .. new_path),
              \ lnum: new_lnum, col: 1, text: line[1:],
              \ module: printf('%s:%s +', strpart(hash, 0, 8), new_path),
              \ commit: hash, patch: line, path: new_path})
      endif
      let new_lnum += 1
    endif
  endfor
  return items
endfunction
""}}}

""""""""""""""""""""""""" Line log """"""""""""""""""""""""""" {{{
" Every commit that changed the file. ':0Gclog' logs the file of the current
" buffer, '--follow' is what carries the log past its renames.
function! git#FileLog()
  0Gclog! --follow
  let items = getqflist()

  " Git failures come back as entries pointing nowhere. File log entries carry
  " no line number, so only the buffer tells them apart
  let errors = filter(copy(items), '!v:val.bufnr')
  if !empty(errors)
    " Drop the list fugitive just pushed, we are not showing it
    cclose
    silent! colder
    return init#ShowErrors(map(errors, 'v:val.text'))
  endif
  call qutil#SetQuickfix(items, 'File log', #{replace: v:true})
endfunction

" Every past version of the lines under the cursor. ':Gclog' already loads the
" fugitive objects at the right lines, we only swap the commit subject for the
" lines as they read in that commit.
function! git#LineLog(line1, line2)
  " Whole buffer means the file itself: 'git log -L' would walk it line by line
  " only to stop at the rename the file log follows through
  if a:line1 <= 1 && a:line2 >= line('$')
    return git#FileLog()
  endif

  " Both the working copy entry and the dedupe below look at the buffer we were
  " called from, ':Gclog!' does not jump so it is still the current one
  let cur_bufnr = bufnr()
  let cur_lines = getline(a:line1, a:line2)

  exe printf("%d,%dGclog!", a:line1, a:line2)
  let items = getqflist()

  " Git failures come back as entries pointing nowhere
  let errors = filter(copy(items), '!v:val.bufnr || !v:val.lnum')
  if !empty(errors)
    " Drop the list fugitive just pushed, we are not showing it
    cclose
    silent! colder
    return init#ShowErrors(map(errors, 'v:val.text'))
  endif

  " 'git log -L' opens its hunk at the range, so the lines we want start there.
  " Past versions can be shorter, getbufline stops at the end of the object.
  let versions = []
  for item in items
    call bufload(item.bufnr)
    call add(versions, getbufline(item.bufnr, item.lnum, item.lnum + a:line2 - a:line1))
    " let item.module ..= ' ' .. item.text
    let item.text = trim(get(versions[-1], 0, ''))
  endfor

  " The newest commit that touched the range is only worth opening as an object
  " while it reads differently from what we have in front of us
  if !empty(versions) && versions[0] == cur_lines
    let items[0].bufnr = cur_bufnr
    let items[0].lnum = a:line1
  else
    " No module, so it shows up as the plain file it is
    call insert(items, #{bufnr: cur_bufnr, lnum: a:line1, col: 1,
          \ text: trim(get(cur_lines, 0, ''))})
  endif
  call qutil#SetQuickfix(items, 'Line log', #{replace: v:true})
endfunction
""}}}

""""""""""""""""""""""""" Worktree """"""""""""""""""""""""""" {{{
" Every repo gets its own directory under the root. One shared path used to make
" fugitive hand out the previous repo's git dir: it memoizes path -> git dir in
" script local dictionaries that nothing invalidates, so recycling the path
" across repos left it resolving to a git dir that had since been pruned.
function! git#WorktreeRoot()
  return stdpath("state") .. "/worktree"
endfunction

" Takes a repo path or a bare name, so ~/bd-video and 'bd-video' agree.
function! git#WorktreePath(repo)
  const name = fnamemodify(substitute(a:repo, '/\+$', '', ''), ":t")
  return empty(name) ? '' : git#WorktreeRoot() .. "/" .. name
endfunction

" A worktree stands in for the repo it came from wherever the repo is what
" matters, such as which build command to run.
function! git#SourceRepo(worktree)
  const root = git#WorktreeRoot()
  if a:worktree ==# root
    " The root holds worktrees, it is not one itself.
    return ''
  endif
  if stridx(a:worktree, root .. "/") != 0
    return a:worktree
  endif
  const common = init#SystemOrThrow(["git", "-C", a:worktree, "rev-parse", "--git-common-dir"])[0]
  return fnamemodify(common, ":h")
endfunction

" Opens an already created worktree, by name or by the repo it belongs to.
function! git#WorktreeCommand(name)
  if !empty(a:name)
    let path = git#WorktreePath(a:name)
  else
    let repo = git#SourceRepo(FugitiveWorkTree())
    let path = empty(repo) ? git#WorktreeRoot() : git#WorktreePath(repo)
  endif

  if !isdirectory(path)
    return s:OfferWorktree(a:name, path)
  endif
  exe "e " .. path
endfunction

" A missing worktree is offered for creation, on a freshly fetched origin branch
" picked from a list, newest first.
function! s:OfferWorktree(name, path)
  " Resolved the way :Repos does, git needs the full path
  let repos = empty(a:name) ? [git#SourceRepo(FugitiveWorkTree())]
        \ : qutil#GetRepos()->qutil#CommandPass(a:name)
  let repo = len(repos) == 1 ? repos[0] : ''
  if empty(repo)
    return init#Warn("No worktree at %s!", a:path)
  endif
  try
    let git_dir = FugitiveExtractGitDir(repo)
    call git#ExecuteOrThrow([git_dir, "fetch", "origin"], "Failed to fetch!")
    let branches = git#ExecuteOrThrow([git_dir, "for-each-ref", "--sort=-committerdate",
          \ "--format=%(refname:lstrip=3)", "refs/remotes/origin/"])
    call filter(branches, 'v:val !=# "HEAD"')
    let nr = qutil#CreateOneShotQuickfix(branches, 'Worktree ' .. fnamemodify(repo, ":t"),
          \ expand("<SID>") .. "OnWorktreeBranch", repo)
    if nr > 0
      redraw
      echo printf("No worktree for %s yet, select a branch to create it on", fnamemodify(repo, ":t"))
    endif
  catch
    echo v:exception
  endtry
endfunction

" A local branch is kept as it is, unpushed commits and all. Only a branch that
" exists on origin alone gets a local one tracking it.
function! s:OnWorktreeBranch(repo, branch)
  try
    let git_dir = FugitiveExtractGitDir(a:repo)
    if empty(git#GetRefs('refs/heads/', a:branch, git_dir)->filter('v:val ==# a:branch'))
      call git#TrackBranch("", a:branch, git_dir)
    endif
    call git#OpenWorktree(a:branch, a:repo, #{})
  catch
    echo v:exception
  endtry
endfunction

" Deletes a worktree, by name or by the repo it belongs to.
function! git#DeleteWorktreeCommand(name)
  if !empty(a:name)
    let path = git#WorktreePath(a:name)
  else
    let path = git#WorktreePath(git#SourceRepo(FugitiveWorkTree()))
  endif

  if empty(path) || !isdirectory(path)
    return init#Warn("No worktree at %s!", path)
  endif
  try
    " Resolve the repo while the worktree still points at it
    call git#CloseWorktree(git#SourceRepo(path))
    echo "Deleted " .. path
  catch
    echo v:exception
  endtry
endfunction

" The open worktrees plus every repo :Repos knows of, since a missing worktree
" is offered for creation.
function! WorktreeCompl(ArgLead, CmdLine, CursorPos)
  let worktrees = filter(glob(git#WorktreeRoot() .. "/*", 0, 1), 'isdirectory(v:val)')
  return qutil#FileCompletionPass(worktrees + qutil#GetRepos(), a:ArgLead)
endfunction

function! git#OpenWorktree(branch, repo, make_opts)
  const repo = git#SourceRepo(a:repo)
  if empty(repo)
    return init#Warn("Not inside repo")
  endif

  const path = git#WorktreePath(repo)
  call git#CloseWorktree(repo)

  const git_dir = FugitiveExtractGitDir(repo)
  call git#ExecuteOrThrow([git_dir, "worktree", "add", path, a:branch])
  exe "e " .. path
  silent only
  call git#UpdateSubmodule()

  let cmake = path .. "/CMakeLists.txt"
  if filereadable(cmake)
    call init#CreateClangd()
    call qutil#Make(work#GetMakeCommand(), a:make_opts)
  endif
endfunction

" Only ever this repo's own worktree, so the others stay where they are.
function! git#CloseWorktree(repo)
  const path = git#WorktreePath(a:repo)
  if isdirectory(path)
    if stridx(getcwd(), path) == 0
      exe "cd " .. a:repo
    endif
    call delete(path, 'rf')
    " Unlisted buffers matter too: a file that was only ever peeked at belongs
    " to the worktree that just went away as much as an edited one does.
    let bufs = map(getbufinfo(), 'v:val.bufnr')
    for b in bufs
      if stridx(bufname(b), path) == 0
        silent! exe "bwipeout! " .. b
      endif
    endfor
    call init#SystemOrThrow(["git", "--git-dir=" .. FugitiveExtractGitDir(a:repo), "worktree", "prune"])
  endif
endfunction

""}}}

""""""""""""""""""""""""" Author log """"""""""""""""""""""""""" {{{
" Commits by one author, mine unless another is named. One entry per commit,
" landing in the commit itself the way ':Gs!' does.
function! git#AuthorLog(args)
  let author = a:args
  if empty(author)
    let dict = FugitiveExecute(["config", "user.email"])
    let author = dict['exit_status'] == 0 ? get(dict['stdout'], 0, '') : ''
  endif
  if empty(author)
    return init#Warn("No author to log")
  endif

  try
    let cmd = ["log", "--author=" .. author, "--format=%H%x01%as%x01%s"]
    let lines = git#ExecuteOrThrow(cmd, "No commits by " .. author)
    let items = []
    for line in lines
      let [hash, date, subject] = split(line, "\x01", v:true)
      call add(items, #{filename: FugitiveFind(hash), lnum: 1, col: 1,
            \ text: subject, module: printf('%s %s', strpart(hash, 0, 8), date)})
    endfor
    call qutil#SetQuickfix(items, 'Author')
  catch
    echo v:exception
  endtry
endfunction

" Whoever has committed lately, so a partial name is enough to pick one.
function! AuthorCompl(ArgLead, CmdLine, CursorPos)
  if a:CursorPos < len(a:CmdLine)
    return []
  endif
  let dict = FugitiveExecute(["log", "-n", "1000", "--format=%aE"])
  if dict['exit_status'] != 0
    return []
  endif
  let authors = init#Unique(filter(dict['stdout'], '!empty(v:val)'))
  return filter(authors, 'stridx(v:val, a:ArgLead) >= 0')
endfunction
""}}}

""""""""""""""""""""""""" Install """"""""""""""""""""""""""" {{{
function! git#Install()
  nnoremap <silent> <leader>fug <cmd> call git#EditFugitive()<CR>
  nnoremap <silent> [n <cmd> call git#NextContext(v:true)<CR>
  nnoremap <silent> ]n <cmd> call git#NextContext(v:false)<CR>
  omap an <cmd> call git#ContextMotion()<CR>

  nnoremap <silent> <leader>d <cmd> call git#DiffToggle()<CR>
  autocmd! OptionSet diff call git#DiffToggleMaps()

  command! -nargs=1 -range=1 -addr=other -complete=customlist,BranchCompl Changes
        \ call git#ShowChanges(<q-args>, <count>)

  " No range is the whole file, which git#LineLog logs as the file it is
  command! -nargs=0 -range=% Gl call git#LineLog(<line1>, <line2>)
  command! -nargs=1 -bang -complete=customlist,GsCompl Gs
        \ call git#Search("<bang>", <q-args>)
  command! -nargs=? -complete=customlist,AuthorCompl Ga call git#AuthorLog(<q-args>)

  cabbr Gb Git blame
  cabbr Gd lefta Gdiffsplit

  command! -nargs=? -complete=customlist,UnstagedCompl Dirty
        \ call git#GetUnstaged()->qutil#CommandPass(<q-args>)->qutil#DropInQuickfix("Unstaged")

  command! -nargs=? -complete=customlist,UntrackedCompl Untracked
        \ call git#GetUntracked()->qutil#CommandPass(<q-args>)->qutil#DropInQuickfix("Untracked")

  command! -nargs=? -complete=customlist,BranchCompl Branch call git#BranchCommand(<q-args>)

  command! -nargs=1 -bang -complete=customlist,git#OriginCompl Origin
        \ call git#BranchOrThrow(<q-args>)

  command! -nargs=1 -bang -complete=customlist,git#FetchCompl Fetch call git#TrackBranch("<bang>", <q-args>)

  command! -bang -nargs=0 Pull call git#PullCommand("<bang>")

  command -nargs=1 -bang -complete=customlist,ReflogCompl Reflog
        \ call git#BranchOrThrow(<q-args>)
  cabbr Ref Reference

  command! -nargs=0 Dangle call git#DangleCommand()

  command! -nargs=? -bang -complete=customlist,WorktreeCompl Wtree
        \ if empty("<bang>") |
        \   call git#WorktreeCommand(<q-args>) |
        \ else |
        \   call git#DeleteWorktreeCommand(<q-args>) |
        \ endif

  command! -nargs=? -complete=customlist,BranchCompl Base call init#ToClipboard(git#BaselineOrThrow(<q-args>))
  command! Squash call git#SquashCommand()
  command! Master call git#GoToMaster()
  command! -nargs=? -complete=customlist,BranchCompl Rebase call s:RebaseCommand(<q-args>)
  command! -nargs=? -complete=customlist,ConflictsCompl Conflicts call init#TryCall(expand("<SID>") .. 'Conflicts' .. <q-args>)
  command! -nargs=0 Resolve call git#OursOrTheirs()

  command! -nargs=? -bang -complete=customlist,BranchCompl Review call git#Review("<bang>", <q-args>)
  command! -nargs=0 -bang D Review<bang> HEAD
  command! -nargs=? -bang R Review<bang> <args>
  command! -nargs=0 Uncomplete call git#UncompleteFiles()

  nnoremap <silent> <leader>ok <cmd> call git#CompleteFile()<CR>
  nnoremap <silent> <leader>nok <cmd> call git#PostponeFile()<CR>

  command! -nargs=0 -bang -bar Todo
        \ if empty("<bang>") |
        \   call git#Pickaxe('TODO') |
        \ else |
        \   call git#PickaxeTimeline('TODO') |
        \ endif

  command! -nargs=* -bang Pickaxe
        \ if empty("<bang>") |
        \   call git#Pickaxe(<q-args>) |
        \ else |
        \   call git#PickaxeTimeline(<q-args>) |
        \ endif
endfunction

if get(g:, 'git_install', v:false)
  call git#Install()
endif
""}}}
