CREATE DATABASE RestroomTrackerDB;
GO

USE RestroomTrackerDB;
GO

-- 1. ตารางตั้งค่าระบบ (เก็บเกณฑ์เวลา เช่น 15 นาที และรหัสผ่าน Admin)
CREATE TABLE SystemSettings (
    SettingKey NVARCHAR(50) PRIMARY KEY,
    SettingValue NVARCHAR(255) NOT NULL,
    Description NVARCHAR(255) NULL
);
GO

INSERT INTO SystemSettings (SettingKey, SettingValue, Description)
VALUES 
    (N'TimeLimitMinutes', N'15', N'เกณฑ์ระยะเวลาเข้าห้องน้ำสูงสุด (นาที)'),
    (N'AdminPin', N'1234', N'รหัสผ่านเข้าสู่ระบบหลังบ้าน');
GO

-- 2. ตารางข้อมูลพนักงาน (สำหรับตรวจสอบรหัสบาร์โค้ดตอนสแกน)
CREATE TABLE Employees (
    EmployeeCode NVARCHAR(50) PRIMARY KEY, -- รหัสพนักงาน / รหัสบาร์โค้ด
    FullName NVARCHAR(150) NOT NULL,
    Department NVARCHAR(100) NULL,
    IsActive BIT NOT NULL DEFAULT 1,
    CreatedAt DATETIME2 DEFAULT SYSDATETIME()
);
GO

-- 3. ตารางบันทึกเวลาเข้า-ออกห้องน้ำ
CREATE TABLE RestroomLogs (
    LogID INT IDENTITY(1,1) PRIMARY KEY,
    EmployeeCode NVARCHAR(50) NOT NULL,
    TimeOut DATETIME2 NOT NULL DEFAULT SYSDATETIME(), -- เวลาสแกนออก (เข้าห้องน้ำ)
    TimeIn DATETIME2 NULL,                            -- เวลาสแกนกลับ (ออกจากห้องน้ำ)
    
    -- คำนวณระยะเวลาเป็นวินาทีอัตโนมัติเมื่อสแกนกลับ
    DurationSeconds AS DATEDIFF(SECOND, TimeOut, TimeIn) PERSISTED,
    
    -- แปลงเป็นนาที (ปัดเศษทศนิยม 2 ตำแหน่ง)
    DurationMinutes AS CAST(DATEDIFF(SECOND, TimeOut, TimeIn) / 60.0 AS DECIMAL(10, 2)) PERSISTED,
    
    -- สถานะ: 'ACTIVE' = อยู่ในห้องน้ำ, 'COMPLETED' = กลับออกมาแล้ว
    Status NVARCHAR(20) NOT NULL DEFAULT 'ACTIVE',
    
    CONSTRAINT FK_RestroomLogs_Employees FOREIGN KEY (EmployeeCode) 
        REFERENCES Employees(EmployeeCode)
);
GO

-- สร้าง Index เพื่อช่วยให้หน้า Dashboard และ Leaderboard ดึงข้อมูลได้รวดเร็ว
CREATE INDEX IX_RestroomLogs_TimeOut ON RestroomLogs(TimeOut DESC);
CREATE INDEX IX_RestroomLogs_Status ON RestroomLogs(Status) INCLUDE (EmployeeCode, TimeOut);
GO

CREATE PROCEDURE sp_ScanEmployeeBarcode
    @EmployeeCode NVARCHAR(50)
AS
BEGIN
    SET NOCOUNT ON;

    -- 1. ตรวจสอบว่ามีรหัสพนักงานนี้ในระบบและยังทำงานอยู่หรือไม่
    IF NOT EXISTS (SELECT 1 FROM Employees WHERE EmployeeCode = @EmployeeCode AND IsActive = 1)
    BEGIN
        SELECT 'ERROR' AS ResultStatus, N'ไม่พบรหัสพนักงานนี้ในระบบ หรือพนักงานพ้นสภาพแล้ว' AS Message;
        RETURN;
    END

    DECLARE @ActiveLogID INT;
    DECLARE @TimeLimit INT;
    
    SELECT @TimeLimit = CAST(SettingValue AS INT) 
    FROM SystemSettings WHERE SettingKey = N'TimeLimitMinutes';

    -- 2. เช็กว่าพนักงานคนนี้กำลังเข้าห้องน้ำค้างอยู่หรือไม่ (TimeIn IS NULL)
    SELECT TOP 1 @ActiveLogID = LogID
    FROM RestroomLogs
    WHERE EmployeeCode = @EmployeeCode AND TimeIn IS NULL
    ORDER BY TimeOut DESC;

    IF @ActiveLogID IS NULL
    BEGIN
        -- กรณีที่ 1: ยังไม่ได้เข้า -> บันทึกเวลา "ออก" ไปเข้าห้องน้ำ (Check-Out)
        INSERT INTO RestroomLogs (EmployeeCode, TimeOut, Status)
        VALUES (@EmployeeCode, SYSDATETIME(), 'ACTIVE');

        SELECT 
            'CHECK_OUT' AS ResultStatus,
            N'บันทึกเวลาเข้าห้องน้ำเรียบร้อย' AS Message,
            SCOPE_IDENTITY() AS LogID,
            @EmployeeCode AS EmployeeCode;
    END
    ELSE
    BEGIN
        -- กรณีที่ 2: กำลังเข้าห้องน้ำอยู่ -> บันทึกเวลา "กลับ" (Check-In)
        UPDATE RestroomLogs
        SET TimeIn = SYSDATETIME(),
            Status = 'COMPLETED'
        WHERE LogID = @ActiveLogID;

        -- ส่งผลลัพธ์พร้อมสีสถานะกลับไปให้หน้าเว็บแสดง Toast แจ้งเตือน
        SELECT 
            'CHECK_IN' AS ResultStatus,
            N'บันทึกเวลากลับเข้าทำงานเรียบร้อย' AS Message,
            l.LogID,
            l.EmployeeCode,
            e.FullName,
            l.DurationMinutes,
            CASE 
                WHEN l.DurationMinutes < @TimeLimit THEN 'GREEN'   -- ปกติ
                WHEN l.DurationMinutes = @TimeLimit THEN 'YELLOW'  -- พอดีเวลา
                ELSE 'RED'                                         -- เกินเวลา
            END AS AlertColor
        FROM RestroomLogs l
        JOIN Employees e ON l.EmployeeCode = e.EmployeeCode
        WHERE l.LogID = @ActiveLogID;
    END
END;
GO

SELECT 
    l.LogID,
    l.EmployeeCode,
    e.FullName,
    e.Department,
    l.TimeOut,
    DATEDIFF(SECOND, l.TimeOut, SYSDATETIME()) AS ElapsedSeconds
FROM RestroomLogs l
JOIN Employees e ON l.EmployeeCode = e.EmployeeCode
WHERE l.TimeIn IS NULL
ORDER BY l.TimeOut ASC;

DECLARE @Limit INT = (SELECT CAST(SettingValue AS INT) FROM SystemSettings WHERE SettingKey = N'TimeLimitMinutes');

SELECT 
    l.LogID,
    l.EmployeeCode,
    e.FullName,
    e.Department,
    l.TimeOut,
    l.TimeIn,
    l.DurationMinutes,
    CASE 
        WHEN l.TimeIn IS NULL THEN N'กำลังเข้าห้องน้ำ'
        WHEN l.DurationMinutes < @Limit THEN N'ปกติ (เขียว)'
        WHEN l.DurationMinutes = @Limit THEN N'พอดีเวลา (เหลือง)'
        ELSE N'เกินเวลา (แดง)'
    END AS StatusLabel
FROM RestroomLogs l
JOIN Employees e ON l.EmployeeCode = e.EmployeeCode
WHERE CAST(l.TimeOut AS DATE) = CAST(SYSDATETIME() AS DATE)
ORDER BY l.TimeOut DESC;

SELECT TOP 10
    e.EmployeeCode,
    e.FullName,
    e.Department,
    COUNT(l.LogID) AS TotalTrips,
    SUM(ISNULL(l.DurationMinutes, 0)) AS TotalMinutes
FROM RestroomLogs l
JOIN Employees e ON l.EmployeeCode = e.EmployeeCode
WHERE CAST(l.TimeOut AS DATE) = CAST(SYSDATETIME() AS DATE)
  AND l.Status = 'COMPLETED'
GROUP BY e.EmployeeCode, e.FullName, e.Department
ORDER BY TotalMinutes DESC;

