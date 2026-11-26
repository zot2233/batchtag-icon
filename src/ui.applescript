on pickAndApply(theItems)
	set home to POSIX path of (path to home folder)
	set supportDir to home & "Library/Application Support/批量打标签/"
	set enginePath to supportDir & "dirtag.py"
	set colorTool to supportDir & "tagcolor.py"
	set pyPath to "/usr/bin/python3"

	set folderPaths to {}
	repeat with anItem in theItems
		set aPath to ""
		try
			set v to contents of anItem
			if (class of v is text) then
				set aPath to v as text
			else
				set aPath to POSIX path of v
			end if
		end try
		if aPath is not "" then
			try
				do shell script "test -d " & quoted form of aPath
				set end of folderPaths to aPath
			end try
		end if
	end repeat
	if (count of folderPaths) = 0 then
		display dialog "请对文件夹使用这个功能（单个文件不行）。" buttons {"好"} default button 1 with title "批量打标签"
		return
	end if

	set {tagList, colorList} to buildTagData()
	set chosen to choose from list tagList with title "批量打标签" with prompt "给文件夹、子文件夹和里面的文件打哪个标签？" default items {item 1 of tagList} OK button name "下一步" cancel button name "取消"
	if chosen is false then return
	set choice to item 1 of chosen

	set chosenIdx to 1
	repeat with k from 1 to count of tagList
		if item k of tagList is choice then set chosenIdx to k
	end repeat

	set tagName to ""
	set colorIdx to item chosenIdx of colorList
	if choice is "✏️ 自定义（手动输入）" then
		set r to display dialog "输入标签名称：" default answer "" with title "自定义标签" buttons {"取消", "确定"} default button "确定"
		set tagName to text returned of r
		if tagName is "" then return
		set cm to choose from list {"🔴 红", "🟠 橙", "🟡 黄", "🟢 绿", "🔵 蓝", "🟣 紫", "⚪️ 灰", "不设颜色"} with title "批量打标签" with prompt "这个标签用什么颜色？" default items {"不设颜色"} OK button name "下一步" cancel button name "取消"
		if cm is false then return
		set colorIdx to colorFor(item 1 of cm)
	else
		set tagName to stripLabel(choice)
		if tagName is "" then return
		if colorIdx is "" then set colorIdx to lookupColor(tagName, colorTool, pyPath)
	end if

	set m to display dialog "应用范围？" & return & "「仅这一层」= 这个文件夹 + 里面直接的文件；「含子文件夹」= 再加上所有子文件夹和它们的文件。" buttons {"仅这一层", "含子文件夹", "取消"} default button 2 with title "批量打标签"
	set mb to button returned of m
	if mb is "取消" then return
	set mode to "deep"
	if mb is "仅这一层" then set mode to "flat"

	set okN to 0
	set skipN to 0
	set failN to 0
	set logPath to ""
	repeat with fp in folderPaths
		set cmd to quoted form of pyPath & " " & quoted form of enginePath & " --tag " & quoted form of tagName & " --color " & quoted form of colorIdx & " --mode " & mode & " " & quoted form of (contents of fp)
		set outText to ""
		try
			with timeout of 3600 seconds
				set outText to do shell script cmd
			end timeout
		on error errMsg
			display dialog "调用引擎失败：" & return & errMsg buttons {"好"} default button 1 with title "批量打标签"
			return
		end try
		set w to words of outText
		repeat with i from 1 to (count of w) - 1
			if (item i of w) is "OK" then set okN to okN + ((item (i + 1) of w) as integer)
			if (item i of w) is "SKIP" then set skipN to skipN + ((item (i + 1) of w) as integer)
			if (item i of w) is "FAIL" then set failN to failN + ((item (i + 1) of w) as integer)
		end repeat
		if outText contains "LOG " then
			set oldD to AppleScript's text item delimiters
			set AppleScript's text item delimiters to "LOG "
			set logPath to item 2 of text items of outText
			set AppleScript's text item delimiters to oldD
		end if
	end repeat

	set colorName to colorLabel(colorIdx)
	if failN > 0 then
		display dialog "完成，但有 " & failN & " 个没成功：" & return & "打上 " & okN & " 个（文件夹也含在内），已存在跳过 " & skipN & " 个。" & return & "颜色：" & colorName & return & return & "失败明细已记在：" & return & logPath buttons {"好"} default button 1 with title "批量打标签"
	else
		display notification "打上 " & okN & " 个（文件夹也含在内），已存在跳过 " & skipN & " 个" with title "标签「" & tagName & "」已应用" subtitle "颜色：" & colorName
	end if
end pickAndApply

on buildTagData()
	set labels to {}
	set colors to {}
	set customs to {}
	try
		do shell script "defaults export com.apple.finder /tmp/.dirtag_finder.plist >/dev/null 2>&1"
		set i to 0
		repeat
			try
				set nm to do shell script "/usr/libexec/PlistBuddy -c 'Print :FavoriteTagNames:" & i & "' /tmp/.dirtag_finder.plist"
			on error
				exit repeat
			end try
			set i to i + 1
			if nm is not "" then
				if nm is not "Red" and nm is not "Orange" and nm is not "Yellow" and nm is not "Green" and nm is not "Blue" and nm is not "Purple" and nm is not "Gray" then
					if customs does not contain nm then
						set end of customs to nm
						set end of labels to "• " & nm
						set end of colors to ""
					end if
				end if
			end if
		end repeat
	end try
	set builtinLabels to {"🔴 红 Red", "🟠 橙 Orange", "🟡 黄 Yellow", "🟢 绿 Green", "🔵 蓝 Blue", "🟣 紫 Purple", "⚪️ 灰 Gray"}
	set builtinColors to {"6", "7", "5", "2", "4", "3", "1"}
	repeat with k from 1 to count of builtinLabels
		set end of labels to item k of builtinLabels
		set end of colors to item k of builtinColors
	end repeat
	set end of labels to "✏️ 自定义（手动输入）"
	set end of colors to "?"
	return {labels, colors}
end buildTagData

on stripLabel(s)
	if s starts with "• " then return text 3 thru -1 of s
	if s contains " " then return word -1 of s
	return s
end stripLabel

on lookupColor(nm, colorTool, pyPath)
	try
		set c to do shell script quoted form of pyPath & " " & quoted form of colorTool & " --tag " & quoted form of nm
		set c to c as text
		if c is "" then return ""
		set cNum to c as integer
		if cNum ≥ 1 and cNum ≤ 7 then return cNum as text
	end try
	return ""
end lookupColor

on colorFor(s)
	if s contains "红" then return "6"
	if s contains "橙" then return "7"
	if s contains "黄" then return "5"
	if s contains "绿" then return "2"
	if s contains "蓝" then return "4"
	if s contains "紫" then return "3"
	if s contains "灰" then return "1"
	return ""
end colorFor

on colorLabel(c)
	if c is "1" then return "灰"
	if c is "2" then return "绿"
	if c is "3" then return "紫"
	if c is "4" then return "蓝"
	if c is "5" then return "黄"
	if c is "6" then return "红"
	if c is "7" then return "橙"
	return "未识别颜色，按无颜色打（访达里给任一项设过色后再跑一次即可自动识别）"
end colorLabel
