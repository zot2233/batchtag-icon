-- 读访达最前窗口里「文件列表」选中行的左上角（屏幕坐标，左上原点）；取宽的那一行以避开边栏
tell application "System Events" to tell process "Finder"
	repeat with wi from 1 to (count of windows)
		try
			set w to window wi
			set sg to UI element 3 of splitter group 1 of w
			set sa to UI element 1 of sg
			set bestX to -1
			set bestY to -1
			set bestW to 0
			repeat with oc in (every outline of sa)
				try
					set sel to (value of attribute "AXSelectedRows" of oc)
					if (count of sel) > 0 then
						set r to item 1 of sel
						set p to position of r
						set s to size of r
						if (item 1 of s) > bestW then
							set bestW to item 1 of s
							set bestX to item 1 of p
							set bestY to item 2 of p
						end if
					end if
				end try
			end repeat
			if bestW >= 280 then return (bestX as string) & "," & (bestY as string)
		end try
	end repeat
	return "none"
end tell
